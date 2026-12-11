// Uses a private fixture server on an ephemeral loopback port.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const http = require('node:http');
const { spawn, execFileSync } = require('node:child_process');
const { wsServer } = require('/Applications/ChatGPT.app/Contents/Resources/cua_node/lib/node_modules/playwright-core/lib/utilsBundle.js');
const binary = `${__dirname}/dist/test-connection`;
async function main() {
  fs.mkdirSync(`${__dirname}/dist`, { recursive: true });
  execFileSync('swiftc', ['-parse-as-library', '-swift-version', '5', '-D', 'LAUNCHER_TEST', '-D', 'CONNECTION_TEST',
    'CodexBackground.swift', 'SkinConnection.swift', 'SkinPreferences.swift', 'test-connection.swift', '-o', binary],
    { cwd: __dirname, stdio: 'inherit' });
  let mode = 'delayed', received = 0;
  const server = http.createServer((req, res) => {
    res.setHeader('Content-Type', 'application/json');
    res.end(JSON.stringify(['main', 'avatar'].map(name => ({
      type: 'page',
      url: 'app://-/index.html' + (name === 'avatar' ? '?initialRoute=%2Favatar-overlay' : ''),
      webSocketDebuggerUrl: `ws://127.0.0.1:${port}/${name}`
    }))));
  });
  const sockets = new wsServer({ server, maxPayload: 40 * 1024 * 1024 });
  sockets.on('connection', (socket, request) => {
    assert.equal(request.url, '/main', 'Never inject into the avatar window');
    socket.on('message', data => {
      received++;
      const { id, method } = JSON.parse(data);
      assert.equal(method, 'Runtime.evaluate');
      if (mode === 'disconnect') { socket.close(); return; }
      socket.send(JSON.stringify({ method: 'Runtime.executionContextCreated', params: {} }));
      const result = mode === 'error'
        ? { exceptionDetails: { text: 'script failed' }, result: {} }
        : { result: { value: mode === 'loading' ? { ready: false } : { active: true } } };
      setTimeout(() => socket.send(JSON.stringify({ id, result })), mode === 'delayed' ? 4000 : 0);
    });
  });
  await new Promise((resolve, reject) => { server.once('error', reject); server.listen(0, '127.0.0.1', resolve); });
  const port = server.address().port;
  const check = (args = []) => new Promise((resolve, reject) => {
    const child = spawn(binary, args, { env: { ...process.env, SKIN_FIXTURE_PORT: String(port) }, stdio: ['ignore', 'pipe', 'pipe'] });
    let output = '';
    child.stdout.on('data', data => output += data);
    child.stderr.on('data', data => output += data);
    child.on('error', reject);
    child.on('exit', code => resolve({ code, output }));
  });
  try {
    for (mode of ['delayed', 'loading', 'error', 'disconnect', 'reconnected']) {
      const result = await check();
      assert.equal(result.code, ['delayed', 'reconnected'].includes(mode) ? 0 : 1, `${mode}: ${result.output}`);
    }
    assert.equal(received, 5);
    const wrongOwner = await check(['--wrong-owner']);
    assert.equal(wrongOwner.code, 1);
    assert.equal(received, 5, 'Never send a skin to another profile or process');
    const burst = await check(['--burst']);
    assert.equal(burst.code, 0);
    assert.equal(received, 6, '50 slider events must coalesce into one injection');
  } finally {
    for (const socket of sockets.clients) socket.terminate();
    await new Promise(resolve => sockets.close(resolve));
    await new Promise(resolve => server.close(resolve));
  }
  const refused = await check();
  assert.equal(refused.code, 1);
  assert.match(refused.output, /未开放皮肤接口/);
  console.log('connection test passed: delayed response, events, loading, error, disconnect, reconnect, refused port');
}
main().catch(error => { console.error(error); process.exitCode = 1; });
