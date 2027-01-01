// times.mjs log ...: the lines "TIME js way i what seconds s" of times.sh as a table, the median and the range of each
import fs from "node:fs";

const found = new Map();
for (const file of process.argv.slice(2))
    for (const line of fs.readFileSync(file, "utf8").split("\n")) {
        const m = /^TIME (\S+) (\S+) \d+ (\S+) ([\d.]+) s/.exec(line);
        if (!m) { if (line.includes("FAILED")) console.log(line); continue; }
        const key = `${m[1].replace(/.*\//, "")} ${m[3].replace(/save[23]/, "later-save").replace("save1", "first-save")}`;
        const row = found.get(key) || found.set(key, { old: [], gxc: [] }).get(key);
        row[m[2]].push(Number(m[4]));
    }
const say = l => { l = l.sort((a, b) => a - b); return l.length ? `${l[l.length >> 1].toFixed(2)} (${l[0].toFixed(2)}-${l.at(-1).toFixed(2)}, ${l.length})` : "-"; };
console.log("seconds, median (range, count): old | gxc");
for (const [key, row] of found) console.log(`${key.padEnd(20)} ${say(row.old).padEnd(26)} | ${say(row.gxc)}`);
