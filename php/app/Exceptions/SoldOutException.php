<?php

namespace App\Exceptions;

use Illuminate\Contracts\Debug\ShouldntReport;
use Illuminate\Http\JsonResponse;
use RuntimeException;

/**
 * 満席。409 {"message": "Sold out"} を返す。
 *
 * 殺到時に数百回起きる想定なので、ログには書かない（ShouldntReport）。
 */
final class SoldOutException extends RuntimeException implements ShouldntReport
{
    public function render(): JsonResponse
    {
        return response()->json(['message' => 'Sold out'], 409);
    }
}
