use laravel::db;
use laravel::http::Created;
use laravel::prelude::*;
use laravel::str::Uuid;
use laravel::validation::invalid;
use serde::Serialize;

use crate::actions;
use crate::models::{Event, Ticket};

#[laravel::input]
#[validate(anyone)]
pub struct StoreTicket {
    #[validate(required, max_length(255))]
    name: String,
    #[validate(required, email, max_length(255))]
    email: String,
}

#[derive(Serialize)]
pub struct TicketResource {
    id: u64,
    event_id: u64,
    code: Uuid,
    qr_url: String,
}

impl From<Ticket> for TicketResource {
    fn from(ticket: Ticket) -> Self {
        Self {
            id: ticket.id,
            event_id: ticket.event_id,
            qr_url: format!("/api/tickets/{}/qr.png", ticket.code),
            code: ticket.code,
        }
    }
}

#[derive(Serialize)]
pub struct TicketCreated {
    data: TicketResource,
}

pub async fn store(event: Event, Valid(form): Valid<StoreTicket>) -> laravel::Result<Created<TicketCreated>> {
    let ticket = match actions::reserve_ticket(&event, &form.name, &form.email).await {
        Err(error) if db::is_unique_violation(&error) => {
            invalid!(email => "The email has already been taken.");
        }
        result => result?,
    };

    Ok(Created(TicketCreated { data: ticket.into() }))
}
