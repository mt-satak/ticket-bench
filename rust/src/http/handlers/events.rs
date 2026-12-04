use laravel::prelude::*;
use laravel::time::Timestamp;
use serde::Serialize;

use crate::models::Event;

#[derive(Serialize)]
pub struct EventResource {
    id: u64,
    title: String,
    venue: String,
    starts_at: Timestamp,
    capacity: i64,
    remaining: i64,
}

impl From<Event> for EventResource {
    fn from(event: Event) -> Self {
        let remaining = event.remaining();

        Self {
            id: event.id,
            title: event.title,
            venue: event.venue,
            starts_at: event.starts_at,
            capacity: event.capacity,
            remaining,
        }
    }
}

#[derive(Serialize)]
pub struct EventPage {
    data: Vec<EventResource>,
    meta: PageMeta,
}

#[derive(Serialize)]
pub struct PageMeta {
    current_page: u64,
    per_page: u64,
    total: u64,
    last_page: u64,
}

#[derive(Serialize)]
pub struct EventDetail {
    data: EventResource,
}

pub async fn index() -> laravel::Result<Json<EventPage>> {
    let events = Event::query()
        .order_by(Event::starts_at)
        .order_by(Event::id)
        .paginate(20)
        .await?;

    let meta = PageMeta {
        current_page: events.current_page(),
        per_page: events.per_page(),
        total: events.total(),
        last_page: events.last_page(),
    };

    Ok(Json(EventPage {
        data: events.map(EventResource::from).into_items(),
        meta,
    }))
}

pub async fn show(event: Event) -> Json<EventDetail> {
    Json(EventDetail { data: event.into() })
}
