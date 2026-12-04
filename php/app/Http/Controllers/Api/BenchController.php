<?php

namespace App\Http\Controllers\Api;

use App\Actions\SeedBenchData;
use App\Http\Controllers\Controller;
use App\Jobs\SendTicketMail;
use App\Models\Ticket;
use Illuminate\Http\JsonResponse;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Queue;
use Illuminate\Support\Facades\Schema;

/**
 * 計測用エンドポイント（docs/PLAN.md「計測用エンドポイント」）。
 */
class BenchController extends Controller
{
    /**
     * キューのテーブル（Laravel 標準のまま）。
     */
    private const QUEUE_TABLES = ['jobs', 'job_batches', 'failed_jobs'];

    /**
     * 1 回の INSERT にまとめるジョブの数。jobs は 6 列なので、
     * プレースホルダーの上限（65,535）を超えないように区切る。
     */
    private const ENQUEUE_CHUNK = 1000;

    /**
     * tickets、events、キューのテーブルを空にして、シードを入れ直す。
     */
    public function reset(SeedBenchData $seed): JsonResponse
    {
        Schema::withoutForeignKeyConstraints(function () {
            foreach (['tickets', 'events', ...self::QUEUE_TABLES] as $table) {
                DB::table($table)->truncate();
            }
        });

        $seed();

        return response()->json(['status' => 'reset']);
    }

    /**
     * 既存チケットの id を順に使って、SendTicketMail を count 件積む。
     */
    public function enqueue(Request $request): JsonResponse
    {
        $count = (int) $request->validate([
            'count' => ['required', 'integer', 'min:1', 'max:100000'],
        ])['count'];

        $tickets = Ticket::query()->orderBy('id')->get();

        if ($tickets->isEmpty()) {
            return response()->json(['message' => 'No tickets. Call /api/bench/reset first.'], 409);
        }

        for ($offset = 0; $offset < $count; $offset += self::ENQUEUE_CHUNK) {
            $jobs = [];
            for ($i = $offset; $i < min($offset + self::ENQUEUE_CHUNK, $count); $i++) {
                $jobs[] = new SendTicketMail($tickets[$i % $tickets->count()]);
            }
            Queue::bulk($jobs);
        }

        return response()->json(['queued' => $count], 202);
    }

    /**
     * キューのテーブルに残っているジョブの数。
     */
    public function queue(): JsonResponse
    {
        return response()->json(['pending' => DB::table('jobs')->count()]);
    }
}
