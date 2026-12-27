// What Chromium tells screen readers of an app, and what the app has for them, in the same lines.

const roles = {
  text_input: "textbox", multiline_text_input: "textbox", search_input: "searchbox", spin_button: "spinbutton", combo_box: "combobox",
  radio_group: "radiogroup", tab_list: "tablist", tab_panel: "tabpanel", menu_bar: "menubar", menu_item: "menuitem",
  menu_item_checkbox: "menuitemcheckbox", menu_item_radio: "menuitemradio", list_box: "listbox", alert_dialog: "alertdialog",
  progress_indicator: "progressbar", list_item: "listitem", column_header: "columnheader", tree_item: "treeitem", image: "img", toggle_switch: "switch",
};
const plain = (s) => s.replace(/\s+/g, " ").trim();

function line(n) {
  const words = [n.role];
  // The browser names those by what is in them.
  if (n.name && n.role !== "row") words.push(JSON.stringify(plain(n.name)));
  if (n.value) words.push(`= ${JSON.stringify(plain(n.value))}`);
  if (n.range) words.push(n.range.map((x) => Math.round(x * 1000) / 1000).join(" "));
  if (n.toggled) words.push(n.toggled);
  if (n.expanded !== null) words.push(n.expanded ? "open" : "closed");
  if (n.sorted) words.push(`sorted ${n.sorted}`);
  if (n.level) words.push(`level ${n.level}`);
  if (n.count) words.push(`${n.position}/${n.count}`);
  for (const f of ["selected", "disabled", "read_only", "required", "invalid", "modal", "focused", "active"]) if (n[f]) words.push(f);
  if (n.description) words.push(`(${plain(n.description)})`);
  return `${"  ".repeat(n.depth)}${words.join(" ")}`;
}

// Boxes that say nothing are left out, and what is in them moves up.
export function settle(nodes) {
  const out = [];
  const above = [];
  for (const n of nodes) {
    while (above.length && above.at(-1).depth >= n.depth) above.pop();
    const silent = n.role === "generic" || (n.role === "group" && !n.name && !n.description);
    const depth = above.filter((a) => !a.silent).length;
    above.push({ depth: n.depth, silent });
    if (!silent) out.push(line({ ...n, depth }));
  }
  return out;
}

export function wanted(told) {
  return settle(told.map((n) => {
    let role = roles[n.role] ?? n.role;
    if (role === "scroll_view") role = "group";
    const seen = { ...n, role };
    // A radio is on or off, not selected; a row's place is in its table, headers counted.
    if (role === "radio") Object.assign(seen, { toggled: n.selected ? "on" : "off", selected: false });
    if (role === "row") Object.assign(seen, { count: 0 });
    // Which of the two is up to the table.
    if (role === "cell") Object.assign(seen, { selected: n.selected || n.toggled === "on", toggled: null });
    if (role === "group" || role === "rowgroup") seen.role = "group";

    return seen;
  }));
}

// `unseen` are ids of elements to leave out.
export async function given(send, id, unseen) {
  const { root } = await send("DOM.getDocument", { depth: -1 });
  const elements = new Map();
  let area;
  let next = false;
  (function visit(n) {
    const attributes = Object.fromEntries(Array.from({ length: (n.attributes?.length ?? 0) / 2 }, (_, i) => n.attributes.slice(i * 2, i * 2 + 2)));
    elements.set(n.backendNodeId, { ...n, attributes });
    if (next && attributes["data-zui"]) area ??= n;
    next = attributes.id === id || (next && n.nodeType !== 1);
    for (const c of n.children ?? []) visit(c);
  })(root);
  const { nodes } = await send("Accessibility.getFullAXTree");
  const by_id = new Map(nodes.map((n) => [n.nodeId, n]));
  const start = nodes.find((n) => n.backendDOMNodeId === area.children[0].backendNodeId);
  const text = (n) => n.nodeType === 3 ? n.nodeValue : (n.children ?? []).map(text).join("");
  const out = [];
  const focused = nodes.find((n) => n.properties?.some((p) => p.name === "focused" && p.value.value) && n.role.value !== "RootWebArea");
  const active = focused?.properties.find((p) => p.name === "activedescendant")?.value.relatedNodes?.[0]?.backendDOMNodeId;
  (function visit(n, depth) {
    const el = elements.get(n.backendDOMNodeId);
    if (!el || el.nodeType !== 1 || unseen.includes(el.attributes.id)) return;
    const has = Object.fromEntries((n.properties ?? []).map((p) => [p.name, p.value.value]));
    const attr = el.attributes;
    let role = attr.role ?? n.role?.value;
    if (el.nodeName === "TEXTAREA" || el.nodeName === "INPUT") role = attr.role ?? "textbox";
    // What the browser made of the role, but for those it names otherwise.
    const computed = n.ignored ? "none" : n.role.value;
    const own = { image: "img", progressbar: "progressbar", none: "generic", combobox: "combobox" }[computed] ?? computed;
    if (attr.role && own.toLowerCase() !== role && !(role === "group" && n.ignored)) role = `${own} for ${role}`;
    if (!attr.role && role !== "textbox") role = (el.children ?? []).some((c) => c.nodeType === 3 && c.nodeValue.trim()) ? "label" : "generic";
    role = { rowgroup: "group", gridcell: "cell" }[role] ?? role;
    const toggled = has.checked ?? has.pressed;
    const number = (name) => Number(attr[name] ?? 0);
    if (n !== start) out.push({
      depth,
      role,
      name: role === "label" ? text(el) : (n.name?.value ?? ""),
      value: attr["aria-valuetext"] ?? (attr["aria-valuenow"] === undefined ? valued(n, el, role) : ""),
      description: n.description?.value && n.description.value !== attr["aria-placeholder"] ? n.description.value : "",
      range: attr["aria-valuenow"] === undefined ? null : [Number(attr["aria-valuenow"]), has.valuemin, has.valuemax],
      toggled: toggled === undefined ? null : { true: "on", false: "off", mixed: "mixed" }[toggled],
      selected: has.selected === true,
      expanded: has.expanded ?? null,
      sorted: { ascending: "up", descending: "down" }[attr["aria-sort"]] ?? null,
      level: number("aria-level"),
      position: number("aria-posinset"),
      count: number("aria-setsize"),
      disabled: has.disabled === true,
      read_only: has.readonly === true && attr["aria-readonly"] === "true",
      required: has.required === true,
      invalid: has.invalid === "true",
      modal: has.modal === true,
      focused: n === focused,
      active: active !== undefined && active === n.backendDOMNodeId,
    });
    for (const c of n.childIds) if (by_id.has(c)) visit(by_id.get(c), depth + 1);
  })(start, -1);
  return settle(out);
}

function valued(n, el, role) {
  if (!["textbox", "searchbox", "combobox", "spinbutton"].includes(role)) return "";
  return String(n.value?.value ?? (el.children ?? []).filter((c) => c.nodeType === 3).map((c) => c.nodeValue).join(""));
}
