<?php

namespace Database\Seeders;

use App\Actions\SeedBenchData;
use Illuminate\Database\Console\Seeds\WithoutModelEvents;
use Illuminate\Database\Seeder;

class DatabaseSeeder extends Seeder
{
    use WithoutModelEvents;

    /**
     * Seed the application's database.
     */
    public function run(SeedBenchData $seed): void
    {
        $seed();
    }
}
