use laravel::db;
use laravel::errors::Status;
use laravel::model::create;
use laravel::str;

use crate::jobs::SendTicketMail;
use crate::models::{Event, Ticket};

#[derive(Debug, thiserror::Error, Status)]
#[error("Sold out")]
#[status(409)]
pub struct SoldOut;

/// Takes a seat with a conditional UPDATE and inserts the ticket in the same transaction (docs/PLAN.md).
/// The confirmation mail job is pushed only after the transaction commits.
pub async fn reserve_ticket(event: &Event, name: &str, email: &str) -> laravel::Result<Ticket> {
    let event_id = event.id;

    db::transaction(async |tx| {
        let updated = db::query!(
            tx,
            "UPDATE events SET reserved_count = reserved_count + 1, updated_at = now()
              WHERE id = {event_id} AND reserved_count < capacity"
        )
        .update()
        .await?;

        if updated == 0 {
            return Err(SoldOut.into());
        }

        let ticket = create!(Ticket {
            event_id,
            name,
            email,
            code: str::uuid(),
        })
        .await?;

        SendTicketMail { ticket: ticket.clone() }.dispatch().await?;

        Ok(ticket)
    })
    .await
}
