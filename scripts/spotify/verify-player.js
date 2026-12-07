// Execute the production SDK adapter with a deterministic Spotify Player. No account or media.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const html = fs.readFileSync(process.argv[2], 'utf8');
const script = html.match(/<script nonce="[^"]+">([\s\S]*?)<\/script>/)[1];
const reports = [], commands = [], listeners = {};
const button = {disabled: true};
let state = null, options, tokenCalls = 0, pagehide;
const player = {
  activateElement: async () => commands.push('activate'),
  getCurrentState: async () => state,
  resume: async () => commands.push('resume'),
  pause: async () => commands.push('pause'),
  seek: async p => commands.push(['seek', p]),
  nextTrack: async () => commands.push('next'),
  previousTrack: async () => commands.push('previous'),
  addListener: (name, callback) => listeners[name] = callback,
  connect: async () => true,
  disconnect: () => commands.push('disconnect'),
};
const context = {
  crypto: {randomUUID: () => 'request-fixture'},
  document: {getElementById: () => button, createElement: () => ({}), head: {appendChild() {}}},
  Spotify: {Player: function (config) {options = config; return player;}},
};
context.window = {webkit: {messageHandlers: {cuePlayer: {postMessage: value => reports.push(value)}}},
  addEventListener: (name, callback) => {if (name === 'pagehide') pagehide = callback;}};
vm.runInNewContext(script, context);
(async () => {
  context.window.onSpotifyWebPlaybackSDKReady();
  listeners.ready({device_id: 'local-cue'});
  assert.equal(button.disabled, false);
  await button.onclick();
  assert.deepEqual(commands, ['activate']); // Unlocking before song selection must not produce a resume error.
  assert.ok(reports.some(x => x.event === 'activated'));
  state = {paused: true, track_window: {current_track: {uri: 'spotify:track:fixture'}}};
  await button.onclick();
  assert.equal(commands.at(-1), 'resume');
  for (const action of ['pause', 'resume', 'next', 'previous']) await context.window.cuePlayback.command(action, 0);
  await context.window.cuePlayback.command('seek', 90_000);
  assert.deepEqual(commands.at(-1), ['seek', 90_000]);
  await context.window.cuePlayback.command('seek', -1);
  assert.deepEqual(commands.at(-1), ['seek', 0]);
  await assert.rejects(context.window.cuePlayback.command('unsupported', 0));
  options.getOAuthToken(value => {assert.equal(value, 'fixture-token'); tokenCalls++;});
  context.window.cuePlayback.token('request-fixture', 'fixture-token');
  context.window.cuePlayback.token('request-fixture', 'fixture-token');
  assert.equal(tokenCalls, 1);
  options.getOAuthToken(() => tokenCalls++);
  pagehide();
  context.window.cuePlayback.token('request-fixture', 'fixture-token');
  assert.equal(tokenCalls, 1);
  assert.equal(commands.at(-1), 'disconnect');
  console.log('Spotify SDK adapter: activation, transport, seek, one-use token delivery and disconnect checks passed. Stub player; no audio proof.');
})().catch(error => {console.error(error); process.exitCode = 1;});
