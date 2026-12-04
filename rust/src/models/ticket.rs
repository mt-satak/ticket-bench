use laravel::model::{BelongsTo, Faker, IntoCreate, create, factory, model};
use laravel::str::{self, Uuid};
use laravel::time::Timestamp;

use crate::models::Event;

#[model]
pub struct Ticket {
    pub id: u64,
    pub event_id: u64,
    pub name: String,
    pub email: String,
    pub code: Uuid,
    pub created_at: Timestamp,
    pub updated_at: Timestamp,

    #[belongs_to]
    pub event: BelongsTo<Event>,
}

#[factory(Ticket)]
pub struct TicketFactory;

impl TicketFactory {
    fn definition(fake: &mut Faker) -> impl IntoCreate<Ticket> {
        create!(Ticket {
            event: Event::factory(),
            name: fake.name(),
            email: fake.unique().email(),
            code: str::uuid(),
        })
    }
}
