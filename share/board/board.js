// Pure board logic, shared by index.html and the node tests.
// memory: {prev: {name: activity}, askingSince: {name: ms}, finished: {name: ms}}
(function (root) {
  function computeBoard(memory, sessions, now) {
    var prev = (memory && memory.prev) || {};
    var askingSince = Object.assign({}, (memory && memory.askingSince) || {});
    var finished = Object.assign({}, (memory && memory.finished) || {});
    var next = {};
    var asking = [], working = [], other = [], events = [];
    sessions.forEach(function (s) {
      var act = s.state === 'alive' ? (s.activity || 'idle') : 'dead';
      next[s.name] = act;
      if (act === 'asking') {
        if (!askingSince[s.name]) { askingSince[s.name] = now; if (prev[s.name] !== undefined) events.push({type: 'asking', name: s.name}); }
        asking.push({name: s.name, since: askingSince[s.name], session: s});
        delete finished[s.name];
        return;
      }
      delete askingSince[s.name];
      if (act === 'working') { working.push({name: s.name, session: s}); delete finished[s.name]; return; }
      if (act === 'idle' && (prev[s.name] === 'working' || prev[s.name] === 'asking') && !finished[s.name]) {
        finished[s.name] = now; events.push({type: 'finished', name: s.name});
      }
      if (!finished[s.name]) other.push({name: s.name, activity: act, session: s});
    });
    // Forget sessions that disappeared.
    Object.keys(finished).forEach(function (n) { if (!(n in next)) delete finished[n]; });
    Object.keys(askingSince).forEach(function (n) { if (!(n in next)) delete askingSince[n]; });
    var done = Object.keys(finished).map(function (n) {
      var s = sessions.filter(function (x) { return x.name === n; })[0];
      return {name: n, since: finished[n], session: s};
    });
    asking.sort(function (a, b) { return a.since - b.since; });          // longest wait first
    done.sort(function (a, b) { return b.since - a.since; });            // newest first
    working.sort(function (a, b) { return a.name < b.name ? -1 : 1; });
    other.sort(function (a, b) { return a.name < b.name ? -1 : 1; });
    return {memory: {prev: next, askingSince: askingSince, finished: finished},
            asking: asking, finished: done, working: working, other: other, events: events};
  }
  function dismiss(memory, name) {
    var m = JSON.parse(JSON.stringify(memory || {}));
    if (m.finished) delete m.finished[name];
    return m;
  }
  var api = {computeBoard: computeBoard, dismiss: dismiss};
  if (typeof module !== 'undefined' && module.exports) module.exports = api; else root.RcmBoard = api;
})(this);
