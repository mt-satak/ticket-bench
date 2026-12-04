use laravel::model::{Faker, HasMany, IntoCreate, create, factory, model};
use laravel::time::{Timestamp, ToSpan};

use crate::models::Ticket;

#[model]
pub struct Event {
    pub id: u64,
    pub title: String,
    pub venue: String,
    pub starts_at: Timestamp,
    pub capacity: i64,
    #[default]
    pub reserved_count: i64,
    pub created_at: Timestamp,
    pub updated_at: Timestamp,

    #[has_many]
    pub tickets: HasMany<Ticket>,
}

impl Event {
    pub fn remaining(&self) -> i64 {
        self.capacity - self.reserved_count
    }
}

#[factory(Event)]
pub struct EventFactory;

impl EventFactory {
    fn definition(fake: &mut Faker) -> impl IntoCreate<Event> {
        create!(Event {
            title: fake.sentence(),
            venue: fake.city(),
            starts_at: fake.future(365.days()),
            capacity: 100,
        })
    }

    pub fn capacity(self, capacity: i64) -> Self {
        self.state(move |event, _| event.capacity(capacity))
    }
}
