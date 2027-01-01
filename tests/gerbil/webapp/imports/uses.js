// What JavaScript gets of modules: the exports, by name and in camel case, and by import(), import('./never.ss') in a comment being nothing
import answer, { greeting, greet, makeAdder } from '../imports-other/words.ss';
import { twice } from "./plain-twice.js";

export const report = async () =>
    [greeting, await greet('js'), await (await makeAdder(5))(1), answer, (await import('./pages/three.ss')).three, twice(4)].join();
