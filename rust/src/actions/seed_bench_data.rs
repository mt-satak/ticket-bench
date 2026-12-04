use laravel::db;
use laravel::model::row;
use laravel::prelude::*;
use laravel::str::Uuid;
use laravel::time::{Timestamp, civil};

use crate::models::{Event, Ticket};

pub const HOT_EVENT_ID: u64 = 1;
pub const SOLD_OUT_EVENT_ID: u64 = 52;

struct SeedEvent {
    id: u64,
    title: String,
    venue: String,
    starts_at: Timestamp,
    capacity: i64,
    reserved_count: i64,
}

/// Seeds the same 52 events and 501 tickets as the PHP app, with explicit IDs (docs/PLAN.md).
pub async fn seed_bench_data() -> laravel::Result<()> {
    let mut events = Vec::new();
    let mut tickets = Vec::new();
    let mut ticket_id = 0;

    for event in seed_events()? {
        for n in 1..=event.reserved_count as u64 {
            ticket_id += 1;
            tickets.push(row!(Ticket {
                id: ticket_id,
                event_id: event.id,
                name: format!("Seed {}-{n}", event.id),
                email: format!("seed-{}-{n}@example.com", event.id),
                code: seed_code(event.id, n),
            }));
        }

        events.push(row!(Event {
            id: event.id,
            title: event.title,
            venue: event.venue,
            starts_at: event.starts_at,
            capacity: event.capacity,
            reserved_count: event.reserved_count,
        }));
    }

    db::transaction(async |_| {
        Event::insert(events).await?;
        Ticket::insert(tickets).await?;

        Ok(())
    })
    .await
}

/// The seeded ticket code, e.g. event 2's first ticket is 00000000-0000-4000-8000-000000000201.
pub fn seed_code(event_id: u64, n: u64) -> Uuid {
    format!("00000000-0000-4000-8000-{:012}", event_id * 100 + n)
        .parse()
        .expect("seed codes are valid UUIDs")
}

fn seed_events() -> laravel::Result<Vec<SeedEvent>> {
    let mut events = vec![SeedEvent {
        id: HOT_EVENT_ID,
        title: "Hot Event".to_owned(),
        venue: "LAND".to_owned(),
        starts_at: utc(civil::date(2027, 1, 1))?,
        capacity: 100,
        reserved_count: 0,
    }];

    for id in 2..=51 {
        events.push(SeedEvent {
            id,
            title: format!("Event {id}"),
            venue: format!("Venue {}", id % 5),
            starts_at: utc(civil::date(2027, 1, 1).plus((id as i64).days()))?,
            capacity: 500,
            reserved_count: 10,
        });
    }

    events.push(SeedEvent {
        id: SOLD_OUT_EVENT_ID,
        title: "Sold Out Event".to_owned(),
        venue: "LAND".to_owned(),
        starts_at: utc(civil::date(2027, 3, 1))?,
        capacity: 1,
        reserved_count: 1,
    });

    Ok(events)
}

fn utc(date: civil::Date) -> laravel::Result<Timestamp> {
    Ok(date.at(0, 0, 0, 0).in_tz("UTC")?.timestamp())
}
