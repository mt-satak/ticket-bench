use laravel::db;
use laravel::prelude::*;
use laravel::queue;
use serde_json::{Value, json};

use crate::jobs::SendTicketMail;
use crate::models::Ticket;

#[laravel::input]
#[validate(anyone)]
pub struct EnqueueJobs {
    #[validate(required, min_value(1), max_value(100000))]
    count: u32,
}

pub async fn index() -> laravel::Result<Json<Value>> {
    let pending = db::table("jobs").count().await?;

    Ok(Json(json!({ "pending": pending })))
}

pub async fn store(Valid(input): Valid<EnqueueJobs>) -> laravel::Result<(StatusCode, Json<Value>)> {
    let tickets = Ticket::query().order_by(Ticket::id).get().await?;

    if tickets.is_empty() {
        laravel::abort!(409, "No tickets. Call /api/bench/reset first.");
    }

    let jobs = (0..input.count as usize).map(|i| SendTicketMail {
        ticket: tickets[i % tickets.len()].clone(),
    });
    queue::bulk(jobs).await?;

    Ok((StatusCode::ACCEPTED, Json(json!({ "queued": input.count }))))
}
