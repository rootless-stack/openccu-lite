import assert from 'node:assert/strict';

const {chromium} = await import(process.env.PLAYWRIGHT_MODULE || 'playwright');
const origin = process.argv[2];
assert.ok(origin, 'Pass the HTTP origin of a fresh test stack');

const browser = await chromium.launch();
try {
    const context = await browser.newContext({locale: 'en-US', ignoreHTTPSErrors: true});
    const page = await context.newPage();
    const api = context.request;

    const credentials = {username: 'browseradmin', password: 'Integration-Test-Only-42!'};
    const setup = await api.post(origin + '/api/auth/v1/setup', {data: credentials});
    assert.ok(setup.ok(), await setup.text());
    const headers = {'X-Occulite-Request': '1'};
    const license = await (await api.get(origin + '/api/system/v1/hmsl')).json();
    if (license.version && !license.accepted) {
        const accepted = await api.post(origin + '/api/system/v1/hmsl/accept', {
            headers, data: {version: license.version, text_sha256: license.text_sha256},
        });
        assert.ok(accepted.ok(), await accepted.text());
    }

    await page.goto(origin + '/system/network');
    await page.waitForURL('**/system/interfaces');
    await page.locator('.ol-systab').click();
    const menu = page.getByRole('menu', {name: 'System'});
    await menu.waitFor();
    assert.deepEqual(await menu.getByRole('menuitem').evaluateAll(
        items => items.map(item => item.getAttribute('href')),
    ), [
        '/system/interfaces', '/system/lan-devices', '/system/keys', '/system/trust',
        '/system/users', '/system/log', '/system/backup', '/system/updates',
    ]);
    const filter = page.getByLabel('Filter the System menu');
    await filter.fill('firewall');
    await page.getByText('Nothing found', {exact: true}).waitFor();
    await filter.fill('');
    await filter.press('ArrowDown');
    await page.keyboard.press('End');
    await page.keyboard.press('Enter');
    await page.waitForURL('**/system/updates');
    await menu.waitFor({state: 'hidden'});

    await page.locator('.ol-addonsbtn').click();
    await page.getByRole('menuitem', {name: 'Manage addons'}).click();
    await page.waitForURL('**/addons');
    const notice = page.getByText('For now, you need to install addons manually on the host.', {exact: true});
    await notice.waitFor();
    await page.reload();
    await notice.waitFor();
    await page.locator('.ol-addonsbtn').click();
    const manager = page.getByRole('menuitem', {name: /Homematic Manager/});
    await manager.waitFor();
    const connected = page.waitForEvent('websocket', {
        predicate: socket => new URL(socket.url()).pathname === '/addons/hmm/api',
    }).then(async socket => {
        await socket.waitForEvent('framereceived');
        return socket;
    });
    await manager.click();
    const socket = await connected;
    const disconnected = socket.waitForEvent('close', {timeout: 5000});
    const logout = await api.post(origin + '/api/auth/v1/logout', {headers});
    assert.ok(logout.ok(), await logout.text());
    await disconnected;
    const denied = await api.get(origin + '/addons/hmm/', {maxRedirects: 0});
    assert.equal(denied.status(), 401);
} finally {
    await browser.close();
}
