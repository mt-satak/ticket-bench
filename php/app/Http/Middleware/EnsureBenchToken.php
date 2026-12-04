<?php

namespace App\Http\Middleware;

use Closure;
use Illuminate\Http\Request;
use Symfony\Component\HttpFoundation\Response;

/**
 * 計測用エンドポイントのガード。
 *
 * BENCH_TOKEN が未設定なら 404、X-Bench-Token が一致しなければ 403。
 */
class EnsureBenchToken
{
    public function handle(Request $request, Closure $next): Response
    {
        $token = (string) config('bench.token');

        if ($token === '') {
            return response()->json(['message' => 'Not Found'], 404);
        }

        if (! hash_equals($token, (string) $request->header('X-Bench-Token'))) {
            return response()->json(['message' => 'Forbidden'], 403);
        }

        return $next($request);
    }
}
