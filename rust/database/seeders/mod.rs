use laravel::db::seeder;

use crate::actions;

#[seeder(default, without_events)]
pub async fn database() -> laravel::Result<()> {
    actions::seed_bench_data().await
}
