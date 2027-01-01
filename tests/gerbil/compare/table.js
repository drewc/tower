// The app of table.ss by hand, without a library: the same DOM.
const adjectives = ["pretty", "large", "big", "small", "tall", "short", "long", "handsome", "plain", "quaint", "clean", "elegant", "easy", "angry", "crazy",
    "helpful", "mushy", "odd", "unsightly", "adorable", "important", "inexpensive", "cheap", "expensive", "fancy"];
const colours = ["red", "yellow", "blue", "green", "pink", "brown", "purple", "brown", "white", "black", "orange"];
const nouns = ["table", "chair", "house", "bbq", "desk", "car", "pony", "cookie", "sandwich", "burger", "pizza", "mouse", "keyboard"];
let seed = 1;
const pick = v => { seed = (seed * 75 + 74) % 65537; return v[seed % v.length]; };
let rows = [], nextId = 1, selected = null;

document.getElementById("app").innerHTML = `<div class="jumbotron"><h1>Table</h1><button id="run">Create 1,000 rows</button><button id="runlots">Create 10,000 rows</button><button id="add">Append 1,000 rows</button><button id="update">Update every 10th row</button><button id="clear">Clear</button><button id="swaprows">Swap Rows</button><input id="search" placeholder="Search" autocomplete="off"></div><table class="table table-hover table-striped test-data"><tbody id="tbody"></tbody></table>`;
const tbody = document.getElementById("tbody");
const template = (() => {
    const t = document.createElement("tbody");
    t.innerHTML = '<tr><td class="col-md-1"></td><td class="col-md-4"><a class="lbl"></a></td><td class="col-md-1"><a class="remove"><span class="remove" aria-hidden="true">x</span></a></td><td class="col-md-6"></td></tr>';
    return t.firstChild;
})();

function add(n) {
    for (let i = 0; i < n; i++) {
        const id = nextId++, label = pick(adjectives) + " " + pick(colours) + " " + pick(nouns);
        const tr = template.cloneNode(true), td = tr.firstChild;
        td.textContent = id;
        td.nextSibling.firstChild.textContent = label;
        tbody.appendChild(tr);
        rows.push({ id, label, node: tr, hidden: false });
    }
}
const clear = () => { tbody.textContent = ""; rows = []; selected = null; };
const create = n => { clear(); add(n); };
function update() {
    for (let i = 0; i < rows.length; i += 10) {
        const r = rows[i];
        r.label += " !!!";
        r.node.firstChild.nextSibling.firstChild.textContent = r.label;
    }
}
function swap() {
    if (rows.length <= 998) return;
    const a = rows[1], b = rows[998], after = b.node.nextSibling;
    rows[1] = b;
    rows[998] = a;
    tbody.insertBefore(b.node, a.node);
    tbody.insertBefore(a.node, after);
}
function remove(id) {
    const i = rows.findIndex(r => r.id === id);
    if (i < 0) return;
    rows[i].node.remove();
    rows.splice(i, 1);
}
function select(id) {
    const r = rows.find(r => r.id === id);
    if (!r) return;
    if (selected) selected.className = "";
    selected = r.node;
    selected.className = "danger";
}
function filter(text) {
    for (const r of rows) {
        const hidden = !r.label.includes(text);
        if (hidden !== r.hidden) { r.hidden = hidden; r.node.hidden = hidden; }
    }
}
const onClick = (name, f) => document.getElementById(name).addEventListener("click", () => f());
onClick("run", () => create(1000));
onClick("runlots", () => create(10000));
onClick("add", () => add(1000));
onClick("update", update);
onClick("clear", clear);
onClick("swaprows", swap);
document.getElementById("search").addEventListener("input", e => filter(e.target.value));
tbody.addEventListener("click", e => {
    const tr = e.target.closest("tr");
    if (!tr) return;
    const id = +tr.firstChild.textContent;
    if (e.target.closest("a.remove") !== null) remove(id); else select(id);
});
document.body.dataset.ready = "1";
