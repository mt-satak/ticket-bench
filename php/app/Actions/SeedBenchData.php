<?php

namespace App\Actions;

use App\Models\Event;
use App\Models\Ticket;
use Carbon\CarbonImmutable;
use Illuminate\Support\Facades\DB;

/**
 * 計測用のシードデータを投入する（docs/PLAN.md「シードデータ」）。
 *
 * 乱数を使わず id を明示するので、Rust 版とまったく同じデータになる。
 * DatabaseSeeder と POST /api/bench/reset の両方から呼ぶ。
 */
final class SeedBenchData
{
    public const HOT_EVENT_ID = 1;

    public const SOLD_OUT_EVENT_ID = 52;

    public function __invoke(): void
    {
        $now = CarbonImmutable::now('UTC')->format('Y-m-d H:i:s');
        $events = [];
        $tickets = [];

        // id=1: 申し込み殺到用の人気イベント（定員 100、チケットなし）
        $events[] = $this->event(self::HOT_EVENT_ID, 'Hot Event', 'LAND', '2027-01-01 00:00:00', 100, 0, $now);

        // id=2〜51: 通常イベント（定員 500、既存チケット 10 件）
        $base = CarbonImmutable::parse('2027-01-01 00:00:00', 'UTC');
        for ($id = 2; $id <= 51; $id++) {
            $startsAt = $base->addDays($id)->format('Y-m-d H:i:s');
            $events[] = $this->event($id, "Event {$id}", 'Venue '.($id % 5), $startsAt, 500, 10, $now);
        }

        // id=52: 満席イベント（定員 1、既存チケット 1 件）
        $events[] = $this->event(self::SOLD_OUT_EVENT_ID, 'Sold Out Event', 'LAND', '2027-03-01 00:00:00', 1, 1, $now);

        // 既存チケット。id は (event_id, n) の順に 1 から振る
        $ticketId = 0;
        foreach ($events as $event) {
            for ($n = 1; $n <= $event['reserved_count']; $n++) {
                $tickets[] = [
                    'id' => ++$ticketId,
                    'event_id' => $event['id'],
                    'name' => "Seed {$event['id']}-{$n}",
                    'email' => "seed-{$event['id']}-{$n}@example.com",
                    'code' => self::seedCode($event['id'], $n),
                    'created_at' => $now,
                    'updated_at' => $now,
                ];
            }
        }

        DB::transaction(function () use ($events, $tickets) {
            Event::query()->insert($events);
            Ticket::query()->insert($tickets);
        });
    }

    /**
     * シードのチケットコード。例：event 2 の 1 件目は 00000000-0000-4000-8000-000000000201
     */
    public static function seedCode(int $eventId, int $n): string
    {
        return '00000000-0000-4000-8000-'.str_pad((string) ($eventId * 100 + $n), 12, '0', STR_PAD_LEFT);
    }

    /**
     * @return array<string, int|string>
     */
    private function event(int $id, string $title, string $venue, string $startsAt, int $capacity, int $reserved, string $now): array
    {
        return [
            'id' => $id,
            'title' => $title,
            'venue' => $venue,
            'starts_at' => $startsAt,
            'capacity' => $capacity,
            'reserved_count' => $reserved,
            'created_at' => $now,
            'updated_at' => $now,
        ];
    }
}
