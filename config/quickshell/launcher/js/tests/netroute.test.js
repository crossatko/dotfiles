const test = require("node:test");
const assert = require("node:assert");
const fs = require("fs");
const path = require("path");
const { load } = require("./load");
const N = load("NetRoute.js");

test("exeOf: plain, env wrapper, flatpak", () => {
    assert.strictEqual(N.exeOf(["/usr/bin/steam", "%U"]), "steam");
    assert.strictEqual(N.exeOf(["brave", "--incognito"]), "brave");
    assert.strictEqual(N.exeOf(["env", "GDK_BACKEND=x11", "-u", "/usr/lib/firefox/firefox"]), "firefox");
    assert.strictEqual(N.exeOf(["/usr/bin/flatpak", "run", "org.example.App"]), "");
    assert.strictEqual(N.exeOf([]), "");
});

test("checkApp: names, deny list, duplicates", () => {
    assert.strictEqual(N.checkApp("steam", {}), "");
    assert.notStrictEqual(N.checkApp("", {}), "");
    assert.notStrictEqual(N.checkApp("a b", {}), "");
    assert.notStrictEqual(N.checkApp("..", {}), "");
    assert.notStrictEqual(N.checkApp("Hyprland", {}), "");
    assert.notStrictEqual(N.checkApp("steam", { steam: "lan" }), "");
});

test("labels", () => {
    assert.strictEqual(N.label("tether"), "Phone tether");
    assert.strictEqual(N.label("lan2"), "Wired LAN 2");
    assert.strictEqual(N.stateText("up"), "Connected");
});

test("appChoices: one per executable, sorted, taken and denied left out", () => {
    const c = N.appChoices([
        { name: "Steam", command: ["/usr/bin/steam"] },
        { name: "Brave", command: ["brave"] },
        { name: "Brave (private)", command: ["brave", "--incognito"] },
        { name: "Firefox", command: ["firefox"] },
        { name: "Terminal shell", command: ["zsh"] },
    ], { firefox: "lan" });
    assert.deepStrictEqual(Array.from(c, x => x.exe), ["brave", "steam"]);
});

test("appChoices: the app entry names the row, not one of its game shortcuts", () => {
    const games = [
        { id: "Alpha Quest", name: "Alpha Quest", command: ["steam", "steam://rungameid/111"] },
        { id: "Beta Racer", name: "Beta Racer", command: ["steam", "steam://rungameid/222"] },
    ];
    const withApp = N.appChoices([...games, { id: "steam", name: "Steam", command: ["/usr/bin/steam", "%U"] }], {});
    assert.deepStrictEqual(Array.from(withApp, x => [x.label, x.exe]), [["Steam", "steam"]]);
    const only = N.appChoices(games, {});
    assert.deepStrictEqual(Array.from(only, x => [x.label, x.exe]), [["steam", "steam"]]);
});

test("slots and deny list match the netroute program", () => {
    const src = fs.readFileSync(path.join(__dirname, "../../../../netroute/bin/netroute"), "utf8");
    const slots = /SLOTS = \(([^)]*)\)/.exec(src)[1].match(/"[^"]+"/g).map(s => s.slice(1, -1));
    assert.deepStrictEqual(Array.from(N.SLOTS), slots);
    const deny = /DENY_APPS = \{([^}]*)\}/.exec(src)[1].match(/"[^"]+"/g).map(s => s.slice(1, -1));
    assert.deepStrictEqual(Array.from(N.DENY).sort(), deny.sort());
});
