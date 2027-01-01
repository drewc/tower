#!/usr/bin/env node
// npm create gerbil-web FOLDER (and gerbil-web new FOLDER): a new web app in Gerbil. It only writes files; what builds them comes with the install.
import fs from "node:fs";
import path from "node:path";
import { pathToFileURL } from "node:url";

// A new project in folder, which is not there or empty: the files of template/, and a package.json
export function create(folder) {
    if (fs.existsSync(folder) && fs.readdirSync(folder).length) throw new Error(`gerbil web: ${folder} is not empty`);
    const version = JSON.parse(fs.readFileSync(path.join(import.meta.dirname, "package.json"), "utf8")).version;
    fs.cpSync(path.join(import.meta.dirname, "template"), folder, { recursive: true });
    const name = path.basename(folder).toLowerCase().replace(/[^a-z0-9._-]+/g, "-").replace(/^[._]+/, "") || "app";
    fs.writeFileSync(path.join(folder, "package.json"), JSON.stringify({ name, private: true, type: "module",
        scripts: { dev: "gerbil-web serve", build: "gerbil-web build", preview: "gerbil-web preview" },
        devDependencies: { "gerbil-web": `^${version}` } }, null, 2) + "\n");
    // not a file of template/: npm leaves .gitignore out of a package
    fs.writeFileSync(path.join(folder, ".gitignore"), "node_modules/\ndist/\n");
    // with the program that was asked to do this
    const npm = (process.env.npm_config_user_agent || "npm").split("/")[0];
    console.log(`${folder} is made. The install brings the compiler (some tens of MB):\n\n  cd ${path.relative(process.cwd(), folder) || "."}\n` +
        `  ${npm} install\n  ${npm} run dev`);
}

// run as a command, by its own name or a link to it
if (process.argv[1] && import.meta.url === pathToFileURL(fs.realpathSync(process.argv[1])).href) {
    if (process.argv.length !== 3 || process.argv[2].startsWith("-")) { console.error("usage: npm create gerbil-web FOLDER"); process.exit(2); }
    try { create(path.resolve(process.argv[2])); } catch (e) { console.error(e.message); process.exit(1); }
}
