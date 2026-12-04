Hi {{ $ticket->name }},

Your ticket has been issued.

Code: {{ $ticket->code }}
QR: /api/tickets/{{ $ticket->code }}/qr.png
