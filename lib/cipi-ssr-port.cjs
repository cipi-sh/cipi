'use strict';
// Cipi — the port of an app's Inertia SSR server.
//
// Inertia's SSR server (node bootstrap/ssr/app.js) listens where its bundle
// says: port 13714 on every address of the server, written at build time, with
// nothing read from the environment. Cipi runs one of these per Laravel Go
// app, so each needs a port of its own, and none of them has to answer outside
// the server. Node loads this file before the bundle (node --require …) with
// the app's port in CIPI_SSR_PORT: every TCP listen of the process is moved to
// 127.0.0.1:<that port>. Unix sockets and handles passed in are left alone,
// and so is everything when CIPI_SSR_PORT is not a port.
//
// The bundle still logs the port it was built with ("Starting SSR server on
// port 13714…"): the one it listens on is in `cipi node status <app>`.
const port = Number(process.env.CIPI_SSR_PORT);
if (Number.isInteger(port) && port >= 1024 && port <= 65535) {
    const net = require('net');
    const listen = net.Server.prototype.listen;
    net.Server.prototype.listen = function (...args) {
        const first = args[0];
        if (first !== null && typeof first === 'object'
            && !('path' in first) && !('fd' in first) && !('handle' in first) && !('_handle' in first)) {
            // listen({ port, host, … })
            args[0] = Object.assign({}, first, { port, host: '127.0.0.1' });
        } else if (typeof first === 'number' || (typeof first === 'string' && /^[0-9]+$/.test(first))) {
            // listen(port[, host][, backlog][, callback])
            args[0] = port;
            if (typeof args[1] === 'string') {
                args[1] = '127.0.0.1';
            } else {
                args.splice(1, 0, '127.0.0.1');
            }
        }
        return listen.apply(this, args);
    };
}
