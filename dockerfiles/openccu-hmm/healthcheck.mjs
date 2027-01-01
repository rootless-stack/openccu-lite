import {connect} from 'node:net';

const socket = connect({host: '127.0.0.1', port: 8090});
socket.once('connect', () => socket.destroy());
socket.once('error', () => { process.exitCode = 1; });
socket.setTimeout(3000, () => socket.destroy(new Error('Manager did not respond')));
