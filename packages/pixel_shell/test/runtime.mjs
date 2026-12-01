import test from 'node:test';
import assert from 'node:assert/strict';
import * as tui from '../build/dev/javascript/pixel_shell/pixel_shell.mjs';
const enter = s => tui.terminal_input(s,'\r');
const paste = (s, text) => tui.terminal_input(s, '\x1b[200~'+text+'\x1b[201~');
const screen = s => tui.frame(s,64,20).replace(/\x1b\[[0-9;]*[Hm]/g,'');

test('CLI structural insert, integer dialog, run and history navigation', () => {
  let s=tui.terminal_input(tui.init(),'n');
  assert.match(screen(s),/Integer/);
  s=enter(enter(tui.terminal_input(s,'42')));
  assert.match(screen(s),/= 42/);
  assert.match(tui.frame(s,64,20),/\x1b\[35m42/);
  assert.match(screen(tui.terminal_input(s,'\x1b[A')),/selected history/);
});
test('typed phone effects use the CLI continuation and history', () => {
  let s=enter(paste(tui.init(),'let _ = perform WifiList({}) perform WifiConnect({name: "test", password: "test-pass"})'));
  let req=tui.pending(s);assert.equal(req.label,'WifiList');
  s=tui.reply(s,req.id,req.label,'{"ok":["test"]}');req=tui.pending(s);
  assert.equal(req.label,'WifiConnect');assert.deepEqual(req.argument,{name:'test',password:'test-pass'});
  s=tui.reply(s,req.id,req.label,'{"ok":"test"}');assert.ok(tui.pending(s) instanceof tui.Idle);
  assert.match(screen(s),/Ok/);
});
test('cancelling the camera run ignores its late reply', () => {
  const s=enter(paste(tui.init(),'perform TakePhoto({})'));
  const req=tui.pending(s);assert.equal(req.label,'TakePhoto');
  const cancelled=tui.terminal_input(s,'\x1b');
  assert.match(screen(cancelled),/Cancelled/);
  assert.equal(screen(tui.reply(cancelled,req.id,req.label,'{"ok":"content://photo"}')),screen(cancelled));
});

test('a scanned network resumes a typed EYG result without QR credentials', () => {
  const s=enter(paste(tui.init(),'match perform WifiScan({}) { Ok(ssid) -> { ssid } Error(_) -> { "cancelled" } }'));
  const req=tui.pending(s);
  assert.equal(req.label,'WifiScan'); assert.deepEqual(req.argument,{});
  assert.match(screen(tui.reply(s,req.id,req.label,'{"ok":"lab-wifi"}')),/= lab-wifi/);
  assert.match(screen(tui.reply(s,req.id,req.label,'{"error":"Wi-Fi scan cancelled"}')),/= cancelled/);
});
