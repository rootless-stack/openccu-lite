import {randomBytes} from 'node:crypto';
import {readFile, writeFile, rename} from 'node:fs/promises';
import {runCli} from './app/dist/cli.js';

if (process.argv.includes('--version')) {
    process.exitCode = (await runCli({argv: ['--version']})).code;
} else {
    await start();
}

async function start() {
    const configPath = '/data/config.json';
    let profile;
    try {
        profile = JSON.parse(await readFile(configPath, 'utf8'));
    } catch (error) {
        if (error.code !== 'ENOENT') throw error;
        profile = {};
    }
    const endpoint = 'http://127.0.0.1:8183';
    profile.connection = {...profile.connection, metaUrl: endpoint, rega: false};
    await writeFile(configPath + '.tmp', JSON.stringify(profile) + '\n', {mode: 0o600});
    await rename(configPath + '.tmp', configPath);

    const run = await runCli({
        argv: [
            '--local',
            '--ccu', '127.0.0.1',
            '--base', '/addons/hmm',
            '--host', '127.0.0.1',
            '--port', '8090',
            '--no-issue-cookie',
            '--auth-mode', 'occulite',
            '--occulite-url', endpoint,
            '--data-dir', '/data',
        ],
        env: {...process.env, HMM_TOKEN: randomBytes(32).toString('hex'), HMM_LOG_LEVEL: 'info'},
    });
    if (run.code !== 0 || !run.host) process.exitCode = run.code;
}
