// drive.js: starts the program, then uses the app as a user does, and says to page.py what it sees.
const report = line => fetch("/report", { method: "POST", body: line });
const errors = [];
const console_error = console.error.bind(console);
console.error = (...l) => { errors.push(l.join(" ")); console_error(...l); };
const wait = async (what, test) => {
    for (let i = 0; i < 500; i++) { const x = test(); if (x) return x; await new Promise(r => setTimeout(r, 10)); }
    throw new Error("never: " + what + (errors.length ? "; errors: " + errors.join(" | ") : ""));
};
(async () => {
    try {
        // Leave while the second file is on its way (page.py, HUNT_LEAVE): the page that comes then is as any other
        if (!sessionStorage.getItem("left") && (await fetch("/leave")).ok) {
            sessionStorage.setItem("left", "1");
            const js = await import("/app.js");
            tower("/app.wasm", { js, write: () => {} }).catch(() => {});
            await new Promise(r => setTimeout(r, 500));
            location.reload();
            return;
        }
        const start = performance.now();
        const js = await import("/app.js");
        const output = [];
        tower("/app.wasm", { js, write: (fd, bytes) => { output.push(new TextDecoder().decode(bytes)); report("output: " + output.at(-1)); } })
            .then(done => report("the program ended: " + done.status), e => report("FAILED: " + (e && e.stack || e)));
        const root = name => document.querySelector(name).shadowRoot;
        const button = await wait("the counter's button", () => root("todo-counter")?.querySelector("button"));
        await report("start ms: " + Math.round(performance.now() - start));
        await report("counter: " + button.textContent);
        button.click();
        await wait("one click", () => button.textContent === "clicked 1 times");
        button.click();
        await wait("two clicks", () => button.textContent === "clicked 2 times");
        await report("counter: " + button.textContent);

        const list = root("todo-list");
        const tip = await wait("the tip", () => list.querySelector("p.tip"));
        await report("tip: " + tip.textContent);
        const input = list.querySelector("input");
        input.value = "buy milk";
        list.querySelector("form").requestSubmit();
        await wait("an item", () => list.querySelector("li"));
        await report("item: " + list.querySelector("li").textContent + "; title: " + document.title + "; field: '" + input.value + "'");
        await report("stored: " + localStorage.getItem("todo-items"));
        const first = list.querySelector("p.tip").textContent;
        list.querySelector("p.tip button").click();
        await wait("another tip", () => list.querySelector("p.tip").textContent !== first);
        await report("tip: " + list.querySelector("p.tip").textContent);

        // An error in a listener, made by a DOM that fails once
        const data = Object.getOwnPropertyDescriptor(CharacterData.prototype, "data");
        Object.defineProperty(CharacterData.prototype, "data", { configurable: true, get: data.get, set() { Object.defineProperty(CharacterData.prototype, "data", data); throw new Error("the DOM fails once"); } });
        button.click();
        await wait("the error", () => errors.length);
        await report("error: " + errors[0].split("\n")[0].slice(0, 150));
        button.click();
        await wait("the program goes on", () => button.textContent === "clicked 4 times");
        await report("counter: " + button.textContent);
        list.querySelector("li button").click();
        await wait("the item gone", () => !list.querySelector("li"));
        await report("items: 0; title: " + document.title);

        // (js-sync procedure), called by the page while the app waits: it answers at once
        const save = new Event("tower-save", { cancelable: true });
        const went = window.dispatchEvent(save);
        const t = performance.now();
        for (let i = 0; i < 20000; i++) towerDouble(i);
        const us = (performance.now() - t) / 20000 * 1000;
        if (went || !save.defaultPrevented || towerDouble(21) !== 42) throw new Error("js-sync: " + went + " " + save.defaultPrevented + " " + towerDouble(21));
        await report("js-sync: prevented, 42; us a call: " + us.toFixed(2));
        await report("done");
    } catch (e) { report("FAILED: " + (e && e.stack || e)); }
})();
