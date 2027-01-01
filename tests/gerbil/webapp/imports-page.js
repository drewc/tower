// imports.html: the program of imports/ in a page whose policy forbids code made from strings (page.py). What it writes goes to page.py, line by line.
const report = line => fetch("/report", { method: "POST", body: line });
let last = Promise.resolve(), text = "";
const said = line => { last = last.then(() => report(line)); };
document.addEventListener("securitypolicyviolation", e => said("FAILED: the policy forbids " + e.violatedDirective));
try {
    const js = await import("/imports.js");
    await tower("/imports.wasm", { js, write: (fd, bytes) => {
        text += new TextDecoder().decode(bytes);
        for (let at; (at = text.indexOf("\n")) >= 0; text = text.slice(at + 1)) said(text.slice(0, at));
    } });
} catch (e) { said("FAILED: " + (e && e.stack || e)); }
