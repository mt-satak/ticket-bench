<?php

namespace App\Actions;

use App\Exceptions\SoldOutException;
use App\Jobs\SendTicketMail;
use App\Models\Event;
use App\Models\Ticket;
use Illuminate\Database\UniqueConstraintViolationException;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Str;

/**
 * 定員つきの申し込み（docs/PLAN.md「定員制御の方式」）。
 *
 * イベント行への条件付き UPDATE で席を確保し、同じトランザクションで tickets に INSERT する。
 * 確認メールのジョブは、コミットが確定してから積む。
 * SELECT ... FOR UPDATE やアプリ側のロックは使わない。
 */
final class ReserveTicket
{
    /**
     * @param  array{name: string, email: string}  $data
     *
     * @throws SoldOutException 満席のとき
     * @throws UniqueConstraintViolationException 同じイベントに同じ email があるとき（ロールバック済み）
     */
    public function __invoke(Event $event, array $data): Ticket
    {
        return DB::transaction(function () use ($event, $data) {
            $updated = DB::update(
                'update events set reserved_count = reserved_count + 1, updated_at = now()
                 where id = ? and reserved_count < capacity',
                [$event->id],
            );

            if ($updated === 0) {
                throw new SoldOutException;
            }

            $ticket = $event->tickets()->create([
                ...$data,
                'code' => (string) Str::uuid(),
            ]);

            // コミットが確定してから確認メールのジョブを積む
            SendTicketMail::dispatch($ticket)->afterCommit();

            return $ticket;
        });
    }
}
