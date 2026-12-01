// node --test tests/js/board.test.js — pure logic of share/board/board.js
const test = require('node:test');
const assert = require('node:assert');
const { computeBoard, dismiss } = require('../../share/board/board.js');
const s = (name, activity, state = 'alive') => ({ name, state, activity, runtime: 'claude' });

test('first view raises no events and puts nothing in finished', () => {
  const v = computeBoard({}, [s('a', 'idle'), s('b', 'working')], 1000);
  assert.deepStrictEqual(v.events, []);
  assert.strictEqual(v.finished.length, 0);
  assert.deepStrictEqual(v.working.map(x => x.name), ['b']);
});

test('working -> idle lands in finished with an event; dismiss removes it', () => {
  const v1 = computeBoard({}, [s('a', 'working')], 1000);
  const v2 = computeBoard(v1.memory, [s('a', 'idle')], 2000);
  assert.deepStrictEqual(v2.finished.map(x => x.name), ['a']);
  assert.deepStrictEqual(v2.events, [{ type: 'finished', name: 'a' }]);
  const v3 = computeBoard(v2.memory, [s('a', 'idle')], 3000);
  assert.deepStrictEqual(v3.events, [], 'no repeat event');
  const v4 = computeBoard(dismiss(v3.memory, 'a'), [s('a', 'idle')], 4000);
  assert.strictEqual(v4.finished.length, 0);
  assert.deepStrictEqual(v4.other.map(x => x.name), ['a']);
});

test('asking is listed longest-wait first and raises one event per transition', () => {
  const v1 = computeBoard({}, [s('a', 'working'), s('b', 'working')], 1000);
  const v2 = computeBoard(v1.memory, [s('a', 'working'), s('b', 'asking')], 2000);
  const v3 = computeBoard(v2.memory, [s('a', 'asking'), s('b', 'asking')], 3000);
  assert.deepStrictEqual(v3.asking.map(x => x.name), ['b', 'a']);
  assert.deepStrictEqual(v3.events, [{ type: 'asking', name: 'a' }]);
});

test('answering (asking -> idle) counts as finished; dead sessions go to other', () => {
  const v1 = computeBoard({}, [s('a', 'asking'), s('d', null, 'dead')], 1000);
  const v2 = computeBoard(v1.memory, [s('a', 'idle'), s('d', null, 'dead')], 2000);
  assert.deepStrictEqual(v2.finished.map(x => x.name), ['a']);
  assert.deepStrictEqual(v2.other.map(x => [x.name, x.activity]), [['d', 'dead']]);
});

test('sessions that disappear are forgotten', () => {
  const v1 = computeBoard({}, [s('a', 'working')], 1000);
  const v2 = computeBoard(v1.memory, [s('a', 'idle')], 2000);
  const v3 = computeBoard(v2.memory, [], 3000);
  assert.deepStrictEqual(v3.memory.finished, {});
});
