/* Shared by the phone page and the TV page. Plain ES5 on purpose: older smart TV browsers run this. */
var SQ = (function () {
  var URL_ = "https://jkkfrcufnwabqylkyxrf.supabase.co";
  var KEY = "sb_publishable_YGGuoFytMLiwsGS305Yo_Q_a2QxIWgV"; // public key, safe to ship
  var ICONS = [["Football",[["american-football","Football"],["helmet","Helmet"],["trophy","Trophy"],["whistle","Whistle"],["foam-finger","Foam finger"],["goalpost","Goalpost"],["referee","Referee"],["stadium","Stadium"],["megaphone","Megaphone"],["sports-medal","Medal"],["money-bag","Money bag"],["crown","Crown"]]],["Party food",[["poultry-leg","Drumstick"],["pizza","Pizza"],["nachos","Nachos"],["hot-dog","Hot dog"],["beer-mug","Beer"],["taco","Taco"],["pretzel","Pretzel"],["guacamole","Guacamole"],["popcorn","Popcorn"],["hamburger","Hamburger"],["bacon","Bacon"],["french-fries","Fries"],["doughnut","Doughnut"],["hot-pepper","Hot pepper"],["garlic","Garlic"],["cucumber","Pickle"]]],["Animals",[["t-rex","T. rex"],["sloth","Sloth"],["shark","Shark"],["goat","Goat"],["raccoon","Raccoon"],["flamingo","Flamingo"],["octopus","Octopus"],["llama","Llama"],["penguin","Penguin"],["eagle","Eagle"],["bear","Bear"],["lion","Lion"],["lobster","Lobster"],["hedgehog","Hedgehog"],["otter","Otter"],["gorilla","Gorilla"],["mammoth","Mammoth"],["beaver","Beaver"],["rooster","Rooster"],["pig-face","Pig"],["frog","Frog"],["snail","Snail"],["unicorn","Unicorn"],["crab","Crab"]]],["Ridiculous",[["roll-of-paper","Toilet paper"],["mirror-ball","Disco ball"],["flying-saucer","UFO"],["duck","Duck"],["gnome","Gnome"],["skull","Skull"],["robot","Robot"],["pile-of-poo","Poop"],["troll","Troll"],["moai","Stone head"],["toilet","Toilet"],["plunger","Plunger"],["cowboy-hat-face","Cowboy"],["clown-face","Clown"],["ghost","Ghost"],["brain","Brain"],["disguised-face","Disguise"],["banana","Banana"],["guitar","Guitar"],["bomb","Bomb"]]]];
  // Bright enough for dark lettering, ordered so the first players look the least alike.
  var COLORS = ["#ff8a70", "#6cc4ff", "#ffd23f", "#93e07f", "#cfa2ff", "#ffa53d", "#4fd8c4", "#ff98cf", "#c6d63c", "#9fb0ff", "#e2b285", "#f3efe0", "#3fb6c6", "#f26d86",
    "#b4ecf9", "#c2ab8f", "#66c98f", "#e58be8", "#ffe9a3", "#8fa3c9", "#ffc2b3", "#a8d8b0", "#d98a4b", "#b9b4e8"];
  function color(i) { return i < COLORS.length ? COLORS[i] : "hsl(" + Math.round(i * 137.5) % 360 + "," + (55 + i % 3 * 15) + "%," + (66 + i % 4 * 5) + "%)"; }
  function esc(s) { return String(s === null || s === undefined ? "" : s).replace(/[&<>"']/g, function (c) { return "&#" + c.charCodeAt(0) + ";"; }); }
  function money(c) { return "$" + (c % 100 ? (c / 100).toFixed(2) : String(c / 100).replace(/\B(?=(\d{3})+$)/g, ",")); }
  function store(k, v) { try { if (v === undefined) return localStorage.getItem("sq." + k) || ""; if (v === null) localStorage.removeItem("sq." + k); else localStorage.setItem("sq." + k, v); } catch (e) {} return ""; }
  function call(fn, args, done) {
    var x = new XMLHttpRequest(); x.open("POST", URL_ + "/rest/v1/rpc/" + fn); x.timeout = 15000;
    x.setRequestHeader("Content-Type", "application/json"); x.setRequestHeader("apikey", KEY);
    x.onload = function () { var j = null; try { j = JSON.parse(x.responseText); } catch (e) {} if (x.status >= 200 && x.status < 300 && j) done(null, j); else done(j && j.code === "P0001" ? j.message : "Something went wrong. Try again in a moment.", null, j && j.code === "P0001"); };
    x.onerror = x.ontimeout = function () { done("No connection. Check your signal and try again."); };
    x.send(JSON.stringify(args));
  }
  function rgb(h) { return [parseInt(h.substr(0, 2), 16), parseInt(h.substr(2, 2), 16), parseInt(h.substr(4, 2), 16)]; }
  function hex(h, d) { return /^[0-9a-f]{6}$/i.test(h || "") ? h : d; }
  function far(a, b) { a = rgb(a); b = rgb(b); return Math.abs(a[0] - b[0]) + Math.abs(a[1] - b[1]) + Math.abs(a[2] - b[2]); }
  function ink(h) { var c = rgb(h); return c[0] * 0.299 + c[1] * 0.587 + c[2] * 0.114 > 150 ? "#17142e" : "#fff"; }
  // Two teams can share a color (Seahawks and Patriots do), so the home team switches to its second color.
  function teamColors(l) {
    var a = hex(l.away.color, "b3402e"), h = hex(l.home.color, "2b5fb3");
    if (far(a, h) < 110) { var alt = hex(l.home.alt, "e8e6f2"); h = far(a, alt) < 110 ? "e8e6f2" : alt; }
    return { away: "#" + a, home: "#" + h, awayInk: ink(a), homeInk: ink(h) };
  }
  function logo(t) { return /^https:\/\/a\.espncdn\.com\//.test(t.logo || "") ? '<img class="logo" src="' + esc(t.logo) + '" alt="" onerror="this.style.display=\'none\'">' : ""; }
  function when(s) {
    if (s.live.tbd) return "Time to be decided";
    var d = new Date(s.kickoff), h = d.getHours(), m = d.getMinutes();
    return ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"][d.getDay()] + " " + (d.getMonth() + 1) + "/" + d.getDate() + ", " + (h % 12 || 12) + (m ? ":" + (m < 10 ? "0" : "") + m : "") + (h < 12 ? " AM" : " PM");
  }
  function status(s) { return s.live.state === "pre" ? when(s) : s.live.detail || ""; }
  function byId(s) { var o = {}; for (var i = 0; i < s.players.length; i++) o[s.players[i].id] = s.players[i]; return o; }
  function sold(s) { var n = 0; for (var i = 0; i < 100; i++) if (s.cells[i]) n++; return n; }
  function current(s) { for (var i = 0; i < 4; i++) if (s.results[i].now) return s.results[i]; return null; }
  // Is the score feed stuck during a game?
  function stale(s, at) { return s.live.state === "in" && !s.live.manual && Date.parse(at.now) - Date.parse(at.checked) > 180000; }
  function qr(text) { var q = qrcode(0, "M"); q.addData(text); q.make(); return q.createSvgTag({ cellSize: 4, margin: 8, scalable: true }); }
  return { ICONS: ICONS, color: color, esc: esc, money: money, store: store, call: call, teamColors: teamColors, logo: logo, when: when, status: status, byId: byId, sold: sold, current: current, stale: stale, qr: qr,
    QN: ["1st quarter", "Halftime", "3rd quarter", "Final"], QS: ["Q1", "Half", "Q3", "Final"], IF: ["if the 1st quarter ended now", "if the half ended now", "if the 3rd quarter ended now", "if the game ended now"] };
})();
