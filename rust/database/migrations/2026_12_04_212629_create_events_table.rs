use laravel::db::AnyTransaction;

pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .create("events", |table| {
            table.id();
            table.string("title");
            table.string("venue");
            table.timestamp("starts_at").index();
            table.big_integer("capacity");
            table.big_integer("reserved_count").default(0);
            table.timestamps();
        })
        .await
}
