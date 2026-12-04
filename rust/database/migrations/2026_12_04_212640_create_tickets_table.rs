use laravel::db::AnyTransaction;

pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .create("tickets", |table| {
            table.id();
            table.foreign_id("event_id").constrained();
            table.string("name");
            table.string("email");
            table.uuid("code").unique();
            table.timestamps();

            table.unique(["event_id", "email"]);
        })
        .await
}
