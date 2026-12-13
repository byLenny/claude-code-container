// Bundled into ../static/vendor/codemirror.js (see package.json). Exposes
// CM.createEditor(parent, {doc, name, onChange, onSave}) to static/panels.js.
import { basicSetup } from "codemirror";
import { EditorView, keymap } from "@codemirror/view";
import { EditorState } from "@codemirror/state";
import { indentWithTab } from "@codemirror/commands";
import { StreamLanguage, indentUnit } from "@codemirror/language";
import { oneDark } from "@codemirror/theme-one-dark";
import { python } from "@codemirror/lang-python";
import { javascript } from "@codemirror/lang-javascript";
import { json } from "@codemirror/lang-json";
import { markdown } from "@codemirror/lang-markdown";
import { html } from "@codemirror/lang-html";
import { css } from "@codemirror/lang-css";
import { xml } from "@codemirror/lang-xml";
import { yaml } from "@codemirror/lang-yaml";
import { java } from "@codemirror/lang-java";
import { shell } from "@codemirror/legacy-modes/mode/shell";
import { toml } from "@codemirror/legacy-modes/mode/toml";
import { dockerFile } from "@codemirror/legacy-modes/mode/dockerfile";

const BY_EXT = {
  py: () => python(), js: () => javascript(), mjs: () => javascript(), cjs: () => javascript(),
  jsx: () => javascript({ jsx: true }), ts: () => javascript({ typescript: true }),
  tsx: () => javascript({ typescript: true, jsx: true }), json: () => json(),
  md: () => markdown(), markdown: () => markdown(), html: () => html(), htm: () => html(),
  css: () => css(), xml: () => xml(), svg: () => xml(), yml: () => yaml(), yaml: () => yaml(),
  java: () => java(), kt: () => java(), sh: () => StreamLanguage.define(shell),
  bash: () => StreamLanguage.define(shell), toml: () => StreamLanguage.define(toml),
};

function languageFor(name) {
  const base = name.split("/").pop().toLowerCase();
  if (base === "dockerfile" || base.startsWith("dockerfile.")) return StreamLanguage.define(dockerFile);
  if (base === ".env" || base.startsWith(".env.")) return StreamLanguage.define(shell);
  const ext = base.includes(".") ? base.split(".").pop() : "";
  return BY_EXT[ext] ? BY_EXT[ext]() : [];
}

export function createEditor(parent, { doc, name, onChange, onSave }) {
  // Keep CRLF files CRLF: CodeMirror otherwise normalizes to \n on save.
  const crlf = (doc.match(/\r\n/g) || []).length;
  const lf = (doc.match(/\n/g) || []).length - crlf;
  const sep = crlf > lf ? "\r\n" : "\n";
  const view = new EditorView({
    parent,
    state: EditorState.create({
      doc,
      extensions: [
        EditorState.lineSeparator.of(sep),
        basicSetup,
        oneDark,
        indentUnit.of("  "),
        languageFor(name),
        keymap.of([
          indentWithTab,
          { key: "Mod-s", preventDefault: true, run: () => { onSave(); return true; } },
        ]),
        EditorView.updateListener.of((u) => { if (u.docChanged) onChange(); }),
        EditorView.theme({ "&": { height: "100%" }, ".cm-scroller": { fontFamily: "ui-monospace, Menlo, Consolas, monospace" } }),
      ],
    }),
  });
  return {
    getValue: () => view.state.sliceDoc(0, view.state.doc.length),
    focus: () => view.focus(),
    destroy: () => view.destroy(),
  };
}
