use laravel::config::database::{ConnectionConfig, Database};
use laravel::config::{self, Env};

#[config::section]
fn database(env: &Env) -> Database {
    let mut database = Database::from_env(env);

    database
        .add_connection(
            "mysql",
            // Same whole-second TIMESTAMP columns as the PHP app...
            ConnectionConfig::new("mysql://root@127.0.0.1/laravel").time_precision(0),
        )
        .apply_env(env);

    database
}
