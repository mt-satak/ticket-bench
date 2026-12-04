use laravel::mail;
use laravel::queue::{Queueable, job};

use crate::mail::TicketIssued;
use crate::models::Ticket;

#[derive(Queueable)]
pub struct SendTicketMail {
    pub ticket: Ticket,
}

#[job]
impl SendTicketMail {
    async fn handle(self) -> laravel::Result<()> {
        mail::to(&self.ticket.email)
            .send(TicketIssued { ticket: self.ticket })
            .await?;

        Ok(())
    }
}
