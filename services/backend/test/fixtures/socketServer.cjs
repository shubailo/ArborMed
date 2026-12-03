const url = new URL(process.env.DATABASE_URL);
if (url.hostname !== '127.0.0.1' || url.pathname !== '/arbormed_bootstrap' ||
    url.search || process.env.NODE_ENV !== 'test') {
    throw new Error('Duel fixture server requires the local bootstrap test database.');
}

const { startServer } = require('../../server');
const server = startServer(0);
server.once('listening', () => process.send(server.address().port));
