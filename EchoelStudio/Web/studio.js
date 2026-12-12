"use strict";

const ui = id => document.getElementById(id);
const utf8 = new TextEncoder();
let session;
let fields = [];
let busy = false;
let exportedValues;

function message(text, error = false) {
  ui("status").textContent = text;
  ui("status").dataset.error = String(error);
}

function safePath(path) {
  return !/[\\\x00-\x1f]/.test(path) && !/^[a-z]:/i.test(path) &&
    path.split("/").every(part => part && part !== "." && part !== "..");
}

async function hash(bytes) {
  const result = new Uint8Array(await crypto.subtle.digest("SHA-256", bytes));
  return Array.from(result, byte => byte.toString(16).padStart(2, "0")).join("");
}

// File inputs are snapshots. Reopen the source on export so a changed document, replaced
// recording or newly added attachment cannot silently be saved under an older song edit.
async function readPackage(files, kind) {
  const members = new Map();
  const directories = new Set();
  function insert(name, read, directory) {
    if (!safePath(name) || members.has(name) || directories.has(name)) {
      throw Error("The package contains an ambiguous file path.");
    }
    if (directory) directories.add(name);
    else members.set(name, read);
  }
  if (kind === "folder") {
    if (files.length && files.every(file => !file.webkitRelativePath)) throw Error(folderHelp);
    for (const file of files) insert(file.webkitRelativePath, () => file.arrayBuffer(), Boolean(file.directory));
  } else {
    const zipBytes = await files[0].arrayBuffer();
    const archive = await JSZip.loadAsync(zipBytes, {checkCRC32: true});
    // JSZip indexes entries by path. Check the directory count before it can silently collapse
    // two identically named members of an ambiguous ZIP.
    const bytes = new DataView(zipBytes);
    let end = bytes.byteLength - 22;
    const limit = Math.max(0,end-65535);
    while (end >= limit && !(bytes.getUint32(end,true) === 0x06054b50 &&
           end+22+bytes.getUint16(end+20,true) === bytes.byteLength)) end--;
    if (end < limit || bytes.getUint16(end+10,true) !== Object.keys(archive.files).length) {
      throw Error("The ZIP has ambiguous entries or needs ZIP64. Open the song folder directly.");
    }
    for (const entry of Object.values(archive.files)) {
      if (entry.unsafeOriginalName && entry.unsafeOriginalName !== entry.name) {
        throw Error("The ZIP contains an unsafe file path.");
      }
      insert(entry.name.replace(/\/$/, ""), () => entry.async("arraybuffer"), entry.dir);
    }
  }
  const manifests = [...members.keys()].filter(name =>
    name === "project.json" || /^[^/]+\.echoel\/project\.json$/i.test(name));
  if (manifests.length !== 1) throw Error("Choose one .echoel package containing project.json and its media.");
  const prefix = manifests[0].slice(0, -"project.json".length);
  const assets = new Map(), outside = new Map();
  for (const [name, read] of members) {
    if (!name.startsWith(prefix)) {
      if (name.startsWith("__MACOSX/") || name === ".DS_Store") {
        const bytes = new Uint8Array(await read());
        outside.set(name,{bytes,digest:await hash(bytes)});
        continue;
      }
      throw Error("The ZIP contains files outside the song. Open the .echoel folder directly.");
    }
    const bytes = new Uint8Array(await read());
    assets.set(name.slice(prefix.length), {bytes, digest: await hash(bytes)});
  }
  const folders = [...directories].filter(n => n.startsWith(prefix) && n !== prefix.slice(0,-1))
    .map(n => n.slice(prefix.length)).filter(Boolean).sort();
  return {assets,folders,outside,prefix};
}

async function directoryFiles(handle) {
  const result = [];
  async function walk(dir,path) {
    for await (const [name,item] of dir.entries()) {
      const member=path+"/"+name;
      if (item.kind==="directory") {
        result.push({webkitRelativePath:member,directory:true});
        await walk(item,member);
      } else {
        const file=await item.getFile();
        result.push({webkitRelativePath:member,arrayBuffer:() => file.arrayBuffer()});
      }
    }
  }
  await walk(handle,handle.name);
  return result;
}

// Find exact scalar token boundaries in the already-validated JSON. Editing a token leaves
// every other byte alone, including unknown keys, whitespace and integers exceeding 2^53.
function editableSpans(text, wanted) {
  const spans = new Map();
  let i = 0;
  function space() { while (i < text.length && /[ \t\r\n]/.test(text[i])) i++; }
  function string() {
    const start = i++;
    while (i < text.length) {
      const c = text[i++];
      if (c === "\\") i++;
      else if (c === '"') break;
    }
    return text.slice(start, i);
  }
  function walk(path) {
    space();
    const start = i;
    if (text[i] === "{") {
      i++; space();
      const seen = new Set();
      while (text[i] !== "}") {
        const key = JSON.parse(string());
        if (seen.has(key)) throw Error("A song object contains duplicate keys; this edit would be ambiguous.");
        seen.add(key);
        space(); i++; walk([...path,key]); space();
        if (text[i] !== ",") break;
        i++; space();
      }
      i++;
    } else if (text[i] === "[") {
      i++; space();
      let index = 0;
      while (text[i] !== "]") {
        walk([...path,index++]); space();
        if (text[i] !== ",") break;
        i++; space();
      }
      i++;
    } else if (text[i] === '"') {
      string();
    } else {
      while (i < text.length && !/[\s,}\]]/.test(text[i])) i++;
    }
    const key = JSON.stringify(path);
    if (wanted.has(key)) spans.set(key, {start,end:i});
  }
  walk([]);
  return spans;
}

function parseSong(pkg) {
  const bytes = pkg.assets.get("project.json").bytes;
  const raw = new TextDecoder("utf-8", {fatal:true,ignoreBOM:true}).decode(bytes);
  const bom = raw.startsWith("\uFEFF") ? "\uFEFF" : "";
  const text = raw.slice(bom.length);
  const doc = JSON.parse(text);
  if (!doc || !Number.isInteger(doc.formatVersion) || doc.formatVersion < 1 || doc.formatVersion > 7 ||
      !Array.isArray(doc.tracks) || typeof doc.name !== "string" || !Number.isFinite(doc.tempo)) {
    throw Error("This editor supports Studio song formats 1–7 with a name, tempo and tracks.");
  }
  if (doc.formatVersion < 6 && doc.tracks.some(track => track?.spatialObject != null)) {
    throw Error("A song with authored 3D objects must use Studio format 6.");
  }
  if (doc.formatVersion < 7 && doc.tracks.some(track => track?.clips?.some(clip =>
    clip.notes?.some(note => note.pitchBends != null)))) {
    throw Error("A song with note pitch curves must use Studio format 7.");
  }
  const ids = new Set();
  const paths = [["name"], ["tempo"]];
  for (const [index,track] of doc.tracks.entries()) {
    if (!track || typeof track.id !== "string" || ids.has(track.id) || typeof track.name !== "string") {
      throw Error("The track list contains a missing or repeated track ID or an unreadable track name.");
    }
    ids.add(track.id);
    paths.push(["tracks",index,"name"]);
    if (Number.isFinite(track.mixer?.volumeDB)) paths.push(["tracks",index,"mixer","volumeDB"]);
    if (Number.isFinite(track.mixer?.pan)) paths.push(["tracks",index,"mixer","pan"]);
    for (const key of ["isMuted", "isSoloed"]) {
      if (typeof track.mixer?.[key] === "boolean") paths.push(["tracks",index,"mixer",key]);
    }
  }
  for (const media of doc.media ?? []) {
    if (!safePath(media.path) || !pkg.assets.has(media.path)) throw Error("A referenced media file is missing: " + media.path);
  }
  return {doc,text,bom,spans:editableSpans(text,new Set(paths.map(p => JSON.stringify(p))))};
}

function fieldText(field) {
  return field.type === "toggle" ? String(field.input.checked) : field.input.value;
}

function valueOf(field) {
  if (field.type === "toggle") return field.input.checked;
  const value = field.input.value;
  if (field.type === "name") {
    const trimmed = value.trim();
    const count = typeof Intl.Segmenter === "function" ?
      [...new Intl.Segmenter(undefined,{granularity:"grapheme"}).segment(trimmed)].length : Array.from(trimmed).length;
    if (!trimmed || count > 128) throw Error("Names need between 1 and 128 characters.");
    return trimmed;
  }
  const number = Number(value);
  if (value.trim() === "" || !Number.isFinite(number) || number < field.min || number > field.max) {
    if (field.type === "pan") throw Error("Pan must be between −1 (left) and +1 (right).");
    throw Error(field.type === "tempo" ? "Tempo must be between 20 and 999 BPM." : "Gain must be between −144 and +6 dB.");
  }
  return number;
}

function changes() {
  return fields.filter(field => fieldText(field) !== String(field.original)).map(field => {
    const value = valueOf(field);
    return {value, original:field.original, ...session.spans.get(JSON.stringify(field.path))};
  }).filter(edit => edit.value !== edit.original);
}

function dirty() { return fields.some(f => fieldText(f) !== String(f.original)); }
function unsaved() {
  return dirty() && (!exportedValues || fields.some((f,i) => fieldText(f) !== exportedValues[i]));
}
function updateButtons() {
  for (const field of fields) field.input.disabled=busy;
  ui("export").disabled = busy || !session || !unsaved();
  ui("revert").disabled = busy || !session || !dirty();
  ui("open-folder").disabled = busy;
  ui("open-zip").disabled = busy;
}
function addField(input,path,original,type,min,max) {
  if (type === "toggle") input.checked = original;
  else input.value = String(original);
  fields.push({input,path,original,type,min,max});
}
function make(tag, text, className) {
  const el = document.createElement(tag);
  if (text !== undefined) el.textContent = text;
  if (className) el.className = className;
  return el;
}
function showSong() {
  const doc = session.doc;
  fields = [];
  ui("editor").hidden = false;
  ui("title").textContent = doc.name;
  ui("summary").textContent = String(doc.tracks.length) + " tracks · " + String(doc.media?.length ?? 0) + " media files";
  ui("count").textContent = doc.tracks.length === 1 ? "1 channel" : doc.tracks.length + " channels";
  const later = doc.tempoChanges?.length ?? 0;
  ui("map-note").textContent = later ? "This sets the starting tempo. The tempo map contains " + later + " later changes." : "";
  addField(ui("name"),["name"],doc.name,"name");
  addField(ui("tempo"),["tempo"],doc.tempo,"tempo",20,999);
  const tracks = ui("tracks");
  tracks.replaceChildren();
  for (const [index,track] of doc.tracks.entries()) {
    const row = make("div",undefined,"track");
    const names = make("div"), gains = make("div");
    const label = make("label","Track " + (index+1) + " name");
    const input = make("input");
    input.id = "name-" + index; input.required = true; label.htmlFor = input.id;
    addField(input,["tracks",index,"name"],track.name,"name");
    const clips = track.clips?.length ?? 0, regions = track.regions?.length ?? 0;
    names.append(label,input,make("p",[String(track.kind ?? "Track"),clips+(clips===1 ? " clip" : " clips"),regions+(regions===1 ? " region" : " regions")].join(" · "),"track-meta"));
    if (track.kind !== "video") {
      for (const [key,type,title,min,max] of [
        ["volumeDB","gain","Gain (dB)",-144,6], ["pan","pan","Pan (−1 to +1)",-1,1]
      ]) {
        if (!Number.isFinite(track.mixer?.[key])) continue;
        const label = make("label",title), control = make("input");
        control.id = type + "-" + index; label.htmlFor = control.id;
        control.type = "number"; control.required = true; control.step = "any";
        control.min = String(min); control.max = String(max);
        control.setAttribute("aria-label","Track " + (index+1) + (type === "gain" ? " gain in dB" : " pan"));
        addField(control,["tracks",index,"mixer",key],track.mixer[key],type,min,max);
        gains.append(label,control);
      }
    }
    const toggles = make("div",undefined,"track-toggles");
    for (const [key,title] of [["isMuted","Mute"],["isSoloed","Solo"]]) {
      if (typeof track.mixer?.[key] !== "boolean") continue;
      const label = make("label"), control = make("input");
      control.type = "checkbox";
      control.setAttribute("aria-label","Track " + (index+1) + " " + title.toLowerCase());
      addField(control,["tracks",index,"mixer",key],track.mixer[key],"toggle");
      label.append(control,document.createTextNode(title)); toggles.append(label);
    }
    if (toggles.childElementCount) names.append(toggles);
    row.append(names,gains); tracks.append(row);
  }
  if (doc.tracks.length === 0) tracks.append(make("p","This song has no tracks.","detail"));
  updateButtons();
}

async function open(files,kind,handle=null) {
  if ((!handle && !files?.length) || busy) return;
  busy=true;updateButtons();message("Reading the song and its media…");
  try {
    const pkg = await readPackage(handle ? await directoryFiles(handle) : files,kind);
    const parsed = parseSong(pkg);
    session = {...parsed,pkg,kind,handle}; exportedValues=undefined; showSong(); message("Song opened.");
  } catch (error) { message(error.message,true); }
  finally { busy=false;updateButtons(); }
}

async function exportCopy(files) {
  if (busy || !session || (!session.handle && !files?.length)) return;
  busy=true;updateButtons();message("Comparing the source with the opened package…");
  try {
    const edits = changes();
    const original = session.pkg;
    const current = await readPackage(session.handle ? await directoryFiles(session.handle) : files,session.kind);
    for (const group of ["assets","outside"]) {
      for (const path of new Set([...original[group].keys(),...current[group].keys()])) {
        if (original[group].get(path)?.digest !== current[group].get(path)?.digest) {
          throw Error("Source conflict at " + path + ". Reopen the changed song before exporting.");
        }
      }
    }
    if (JSON.stringify(original.folders) !== JSON.stringify(current.folders)) {
      throw Error("Source conflict in the package folders. Reopen the changed song before exporting.");
    }
    let text = session.text;
    for (const edit of edits.sort((a,b) => b.start-a.start)) {
      text = text.slice(0,edit.start) + JSON.stringify(edit.value) + text.slice(edit.end);
    }
    const name = valueOf(fields[0]);
    // A short UTF-8-safe folder stem also leaves room for the .echoel suffix and the copy label.
    let stem = "";
    for (const ch of name.replace(/[\\/:*?"<>|\x00-\x1f]/g,"-")) {
      if (utf8.encode(stem+ch).length > 170) break;
      stem += ch;
    }
    stem = stem.replace(/^[. ]+|[. ]+$/g,"") || "Song";
    const folder = stem + " - Browser Edit.echoel";
    const zip = new JSZip();
    for (const dir of current.folders) zip.folder(folder + "/" + dir);
    for (const [path,entry] of current.assets) {
      zip.file(folder+"/"+path,path==="project.json" ? utf8.encode(session.bom+text) : entry.bytes);
    }
    for (const [path,entry] of current.outside) {
      const macPrefix = "__MACOSX/" + current.prefix;
      const mapped = current.prefix && path.startsWith(macPrefix) ? "__MACOSX/"+folder+"/"+path.slice(macPrefix.length) : path;
      zip.file(mapped,entry.bytes);
    }
    const blob = await zip.generateAsync({type:"blob",compression:"DEFLATE",compressionOptions:{level:3}});
    const link = make("a");
    const url = URL.createObjectURL(blob);
    link.href=url;link.download=folder+".zip";document.body.append(link);link.click();link.remove();
    setTimeout(() => URL.revokeObjectURL(url),60000);
    exportedValues=fields.map(fieldText);
    message("Copy exported. Unzip it and open the .echoel folder in Studio.");
  } catch (error) { message(error.message,true); }
  finally { busy=false;updateButtons(); }
}
const folderHelp = "This browser cannot open folders. Zip the .echoel folder and choose Open ZIP.";
const canUploadFolder = "webkitdirectory" in ui("folder");
if (!canUploadFolder && typeof window.showDirectoryPicker !== "function") {
  ui("open-folder").hidden = true;
  ui("summary").textContent = folderHelp;
}
function pick(id) { const input=ui(id);input.value="";input.click(); }
for (const [id,kind] of [["folder","folder"],["zip","zip"]]) {
  ui("open-"+id).addEventListener("click",async () => {
    if (unsaved() && !window.confirm("Replace the current unsaved edits?")) return;
    if (kind==="folder" && typeof window.showDirectoryPicker==="function") {
      try {
        const handle=await window.showDirectoryPicker({mode:"read"});
        await open(null,kind,handle);
        return;
      } catch(error) {
        if (error.name==="AbortError") return;
        if (!["SecurityError","NotAllowedError"].includes(error.name)) {message(error.message,true);return;}
      }
    }
    if (kind === "folder" && !canUploadFolder) { message(folderHelp,true); return; }
    pick(id);
  });
  ui(id).addEventListener("change",event => open(Array.from(event.target.files),kind));
  ui("check-"+id).addEventListener("change",event => exportCopy(Array.from(event.target.files)));
}
ui("editor").addEventListener("input",() => {
  ui("title").textContent = ui("name").value.trim() || session.doc.name;
  updateButtons();
  message(unsaved() ? "Edits ready to export." : "");
});
ui("revert").addEventListener("click",() => { showSong();message("Edits reverted."); });
ui("editor").addEventListener("submit",event => {
  event.preventDefault();
  try {
    if (!changes().length) { message("There are no changed values to export.");return; }
    if (session.handle) { exportCopy(); return; }
    message("Choose the original " + (session.kind==="zip" ? "ZIP" : "folder") + " again to check for changes.");
    pick("check-"+session.kind);
  } catch(error) { message(error.message,true); }
});
window.addEventListener("beforeunload",event => { if (unsaved()) { event.preventDefault();event.returnValue=""; } });
