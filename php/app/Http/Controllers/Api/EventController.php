<?php

namespace App\Http\Controllers\Api;

use App\Http\Controllers\Controller;
use App\Http\Resources\EventResource;
use App\Models\Event;
use Illuminate\Http\Resources\Json\AnonymousResourceCollection;

class EventController extends Controller
{
    /**
     * イベント一覧（20 件ずつ、開催日順）。
     *
     * 標準のページネーション JSON は Rust 版と形が違うので、meta を手でそろえる。
     */
    public function index(): AnonymousResourceCollection
    {
        $events = Event::query()
            ->orderBy('starts_at')
            ->orderBy('id')
            ->paginate(20);

        return EventResource::collection($events->getCollection())->additional([
            'meta' => [
                'current_page' => $events->currentPage(),
                'per_page' => $events->perPage(),
                'total' => $events->total(),
                'last_page' => $events->lastPage(),
            ],
        ]);
    }

    /**
     * イベント詳細と残席数。存在しなければ 404。
     */
    public function show(Event $event): EventResource
    {
        return new EventResource($event);
    }
}
