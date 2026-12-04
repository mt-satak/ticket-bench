use laravel::mail::Mailable;

use crate::models::Ticket;

#[derive(Mailable)]
#[mail(subject = "Your ticket", text = "mail.ticket-issued")]
pub struct TicketIssued {
    pub ticket: Ticket,
}
