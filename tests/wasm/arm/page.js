// the same in Playwright's Chromium: node page.js, in a directory with limit.js and playwright installed
const { chromium } = require("playwright"), fs = require("fs"), path = require("path");
(async () => {
    const source = fs.readFileSync(path.join(__dirname, "limit.js"), "utf8").split('if (typeof module')[0];
    const works = async (b, c, n, t) => {
        const page = await b.newPage();
        try { await page.goto("about:blank"); await page.addScriptTag({ content: source }); await page.evaluate(([c, n, t]) => one(c, n, t), [c, n, t]); return true; }
        catch (e) { if (!works.said) { works.said = true; console.log("    a failing page says: " + e.message.split("\n")[0]); } return false; }
        finally { await page.close().catch(() => {}); }
    };
    const b = await chromium.launch();
    console.log("Chromium", b.version(), process.arch);
    for (const t of ["i64", "i32", "f64"]) for (const c of [0, 16, 128]) {
        let lo = 0, hi = 600;                                  // the first that fails
        if (await works(b, c, hi, t)) { console.log(`${t} caller ${c}: 600 parameters work`); continue; }
        while (lo < hi) { const m = (lo + hi) >> 1; if (await works(b, c, m, t)) lo = m + 1; else hi = m; }
        console.log(`${t} caller ${c}: fails from ${lo}`);
    }
    await b.close();
})();
