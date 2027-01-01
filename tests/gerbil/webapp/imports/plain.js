export default "the default";
export const a = "an export";
export const count = () => globalThis.loaded;
globalThis.loaded = (globalThis.loaded || 0) + 1;
