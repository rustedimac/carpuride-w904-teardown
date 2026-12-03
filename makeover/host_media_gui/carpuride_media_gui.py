#!/usr/bin/env python3
# carpuride_media_gui.py — host-side authoring GUI for the W904 media_manager.
#
# Runs on YOUR computer with the unit's SD card inserted. Reads the SD, previews your
# sounds / wallpapers / icons, lets you assign them to the unit's slots and drop in new
# files, and writes the carpuride_sounds/ , carpuride_wallpapers/ , carpuride_icons/
# folders + their .conf files that the on-device scripts consume at boot.
#
#   python3 -I carpuride_media_gui.py [SD_ROOT]     (default: current directory)
#
# Then open http://127.0.0.1:8787/ (it tries to open your browser automatically).
# No device changes, no network exposure (binds to localhost only), stdlib only.
import sys, os, json, struct, wave, shutil, webbrowser, subprocess
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse, parse_qs, unquote

# SD_ROOT: an explicit path argument wins (handy for scripting/tests); otherwise it's
# chosen with a native folder dialog in __main__ (double-click launch, no typing).
SD_ROOT = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else None
PORT = 8787

def pick_folder():
    """Native 'choose folder' dialog, no third-party deps. Returns a path or None."""
    if sys.platform == "darwin":
        osa = ('set d to (choose folder with prompt '
               '"Select your SD card (or a folder to hold the media)" '
               'default location (POSIX file "/Volumes"))\n'
               'POSIX path of d')
        try:
            r = subprocess.run(["osascript", "-e", osa], capture_output=True, text=True)
            return r.stdout.strip() or None
        except Exception:
            return None
    if sys.platform.startswith("win"):
        ps = ('Add-Type -AssemblyName System.Windows.Forms;'
              '$f=New-Object System.Windows.Forms.FolderBrowserDialog;'
              'if($f.ShowDialog() -eq "OK"){[Console]::Out.Write($f.SelectedPath)}')
        try:
            r = subprocess.run(["powershell", "-NoProfile", "-Command", ps],
                               capture_output=True, text=True)
            return r.stdout.strip() or None
        except Exception:
            return None
    # Linux / other: try tkinter if available, else fall back to a prompt
    try:
        import tkinter, tkinter.filedialog
        root = tkinter.Tk(); root.withdraw()
        p = tkinter.filedialog.askdirectory(title="Select your SD card")
        root.destroy()
        return p or None
    except Exception:
        try:
            return input("Path to SD card / media folder: ").strip() or None
        except EOFError:
            return None

# category -> (folder, conf filename, [slots], expected format label)
CATS = {
    "sounds": {
        "folder": "carpuride_sounds", "conf": "sounds.conf",
        "slots": ["startup", "key", "double_beep", "voice_respond", "cit", "shutdown"],
        "exts": [".wav"], "fmt": "16000 Hz / mono / 16-bit WAV",
        "note": {"shutdown": "not shipped by stock — adding one gives a shutdown sound"},
    },
    "wallpapers": {
        "folder": "carpuride_wallpapers", "conf": "wallpapers.conf",
        "slots": ["bg0", "bg1", "bg2"],
        "exts": [".jpg", ".jpeg"], "fmt": "1600 x 600 JPEG",
        "note": {}, "picker": "These three fill the on-screen Settings → Wallpaper picker.",
    },
    "icons": {
        "folder": "carpuride_icons", "conf": "icons.conf",
        "slots": ["carplay", "airplay", "audio_output", "playback",
                  "settings", "android_auto", "mirror", "wifi_video"],
        "exts": [".png"], "fmt": "120 x 120 PNG (transparent background)",
        "note": {}, "picker": "Home-screen tile icons.",
    },
}

# home-screen tile show/hide (writes carpuride_layout.conf at the SD root)
LAYOUT_SLOTS = ["carplay", "airplay", "audio_output", "playback",
                "settings", "android_auto", "mirror", "wifi_video"]
LAYOUT_PROTECT = {"settings"}          # cannot be hidden (only door back to the menus)
LAYOUT_CONF = "carpuride_layout.conf"

def layout_conf_path(): return os.path.join(SD_ROOT, LAYOUT_CONF)

def read_layout():
    out = {}
    p = layout_conf_path()
    if os.path.isfile(p):
        for line in open(p, errors="replace"):
            line = line.split("#", 1)[0].strip()
            if "=" in line:
                k, v = line.split("=", 1); out[k.strip()] = v.strip()
    return out

def write_layout(mapping):
    lines = ["# carpuride home-screen tiles — written by carpuride_media_gui",
             "# values: show | hide  (omitted = firmware default)"]
    for slot in LAYOUT_SLOTS:
        v = mapping.get(slot, "")
        if v in ("show", "hide"):
            lines.append(f"{slot} = {v}")
    os.makedirs(SD_ROOT, exist_ok=True)
    with open(layout_conf_path(), "w") as f:
        f.write("\n".join(lines) + "\n")

# ---------- format inspectors (return (ok, human_description)) ----------
def inspect_wav(path):
    try:
        with wave.open(path, "rb") as w:
            ch, sw, sr = w.getnchannels(), w.getsampwidth(), w.getframerate()
        ok = (sr, ch, sw) == (16000, 1, 2)
        return ok, f"{sr} Hz / {ch}ch / {sw*8}-bit"
    except Exception as e:
        return False, f"not a readable WAV ({e.__class__.__name__})"

def inspect_jpeg(path):
    try:
        with open(path, "rb") as f:
            d = f.read()
        if d[:2] != b"\xff\xd8":
            return False, "not a JPEG"
        i, n = 2, len(d)
        while i < n:
            if d[i] != 0xFF:
                i += 1; continue
            m = d[i+1]
            if m in (0xC0, 0xC1, 0xC2, 0xC3):      # SOF markers carry dimensions
                h = struct.unpack(">H", d[i+5:i+7])[0]
                w = struct.unpack(">H", d[i+7:i+9])[0]
                # The unit's JPEG decoder only renders what the stock wallpapers use:
                # baseline (SOF0) with 1x1 sampling on every component (4:4:4). Other
                # layouts (progressive, or e.g. ffmpeg's 1x2 "0x12") silently draw BLACK.
                nc = d[i+9]
                samp = {d[i+11+3*k] for k in range(nc)}
                if (w, h) != (1600, 600):
                    return False, f"{w} x {h}"
                if m != 0xC0:
                    return False, f"{w} x {h}, progressive/non-baseline (renders black)"
                if samp != {0x11}:
                    return False, f"{w} x {h}, chroma subsampled (renders black; re-save as 4:4:4)"
                return True, f"{w} x {h}"
            if m in (0xD8, 0xD9) or 0xD0 <= m <= 0xD7:
                i += 2; continue
            i += 2 + struct.unpack(">H", d[i+2:i+4])[0]
        return False, "JPEG, size unknown"
    except Exception as e:
        return False, f"error ({e.__class__.__name__})"

def inspect_png(path):
    try:
        with open(path, "rb") as f:
            sig = f.read(8); f.read(4); ihdr = f.read(4); dims = f.read(8)
        if sig != b"\x89PNG\r\n\x1a\n" or ihdr != b"IHDR":
            return False, "not a PNG"
        w, h = struct.unpack(">II", dims)
        return (w, h) == (120, 120), f"{w} x {h}"
    except Exception as e:
        return False, f"error ({e.__class__.__name__})"

INSPECT = {"sounds": inspect_wav, "wallpapers": inspect_jpeg, "icons": inspect_png}

# ---------- conf read/write (matches the device scripts' "slot = file" grammar) ----------
def cat_dir(cat):      return os.path.join(SD_ROOT, CATS[cat]["folder"])
def conf_path(cat):    return os.path.join(cat_dir(cat), CATS[cat]["conf"])

def read_conf(cat):
    out = {}
    p = conf_path(cat)
    if os.path.isfile(p):
        for line in open(p, "r", errors="replace"):
            line = line.split("#", 1)[0].strip()
            if "=" in line:
                k, v = line.split("=", 1)
                out[k.strip()] = v.strip()
    return out

def write_conf(cat, mapping):
    os.makedirs(cat_dir(cat), exist_ok=True)
    lines = [f"# {CATS[cat]['folder']} — written by carpuride_media_gui",
             f"# format: {CATS[cat]['fmt']}"]
    for slot in CATS[cat]["slots"]:
        if slot in mapping and mapping[slot]:
            lines.append(f"{slot} = {mapping[slot]}")
    with open(conf_path(cat), "w") as f:
        f.write("\n".join(lines) + "\n")

def pool(cat):
    d = cat_dir(cat)
    if not os.path.isdir(d): return []
    exts = CATS[cat]["exts"]
    return sorted(f for f in os.listdir(d)
                  if os.path.splitext(f)[1].lower() in exts and os.path.isfile(os.path.join(d, f)))

def state():
    cats = {}
    for cat, meta in CATS.items():
        conf = read_conf(cat)
        files = []
        for fn in pool(cat):
            ok, desc = INSPECT[cat](os.path.join(cat_dir(cat), fn))
            files.append({"name": fn, "ok": ok, "desc": desc})
        # current selection per slot: conf wins; else filename convention present in pool
        sel = {}
        poolnames = {f["name"] for f in files}
        for slot in meta["slots"]:
            if slot in conf:
                sel[slot] = conf[slot]
            else:
                conv = slot + meta["exts"][0]
                sel[slot] = conv if conv in poolnames else ""
        cats[cat] = {"slots": meta["slots"], "files": files, "sel": sel,
                     "fmt": meta["fmt"], "note": meta.get("note", {}),
                     "picker": meta.get("picker", ""), "ext": meta["exts"][0]}
    lay = read_layout()
    layout = {"slots": LAYOUT_SLOTS, "protect": sorted(LAYOUT_PROTECT),
              "sel": {s: lay.get(s, "") for s in LAYOUT_SLOTS}}
    return {"sd_root": SD_ROOT, "cats": cats, "layout": layout}

def safe_name(name):   # basename only; block traversal
    return os.path.basename(unquote(name)).replace("\x00", "")

# ---------- HTTP ----------
class H(BaseHTTPRequestHandler):
    def _send(self, code, body, ctype="application/json"):
        if isinstance(body, (dict, list)): body = json.dumps(body).encode()
        elif isinstance(body, str): body = body.encode()
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *a): pass

    def do_GET(self):
        u = urlparse(self.path); q = parse_qs(u.query)
        if u.path == "/":
            return self._send(200, PAGE, "text/html; charset=utf-8")
        if u.path == "/api/state":
            return self._send(200, state())
        if u.path == "/api/file":
            cat = q.get("cat", [""])[0]; name = safe_name(q.get("name", [""])[0])
            if cat not in CATS: return self._send(404, {"error": "bad cat"})
            fp = os.path.join(cat_dir(cat), name)
            if not os.path.isfile(fp): return self._send(404, {"error": "no file"})
            ctype = {"sounds": "audio/wav", "wallpapers": "image/jpeg",
                     "icons": "image/png"}[cat]
            with open(fp, "rb") as f: data = f.read()
            return self._send(200, data, ctype)
        return self._send(404, {"error": "not found"})

    def do_POST(self):
        u = urlparse(self.path); q = parse_qs(u.query)
        length = int(self.headers.get("Content-Length", 0))
        body = self.rfile.read(length) if length else b""
        if u.path == "/api/upload":
            cat = q.get("cat", [""])[0]; name = safe_name(q.get("name", [""])[0])
            if cat not in CATS or not name:
                return self._send(400, {"error": "bad request"})
            if os.path.splitext(name)[1].lower() not in CATS[cat]["exts"]:
                return self._send(400, {"error": f"expected {CATS[cat]['exts']}"})
            os.makedirs(cat_dir(cat), exist_ok=True)
            with open(os.path.join(cat_dir(cat), name), "wb") as f: f.write(body)
            return self._send(200, {"ok": True})
        if u.path == "/api/assign":
            try: data = json.loads(body or b"{}")
            except Exception: return self._send(400, {"error": "bad json"})
            cat = data.get("cat")
            if cat == "layout":
                slot, value = data.get("slot"), data.get("value", "")
                if slot not in LAYOUT_SLOTS: return self._send(400, {"error": "bad slot"})
                if value == "hide" and slot in LAYOUT_PROTECT:
                    return self._send(400, {"error": f"{slot} can't be hidden"})
                lay = read_layout()
                if value in ("show", "hide"): lay[slot] = value
                else: lay.pop(slot, None)           # "default"/"" -> firmware default
                write_layout(lay)
                return self._send(200, {"ok": True, "layout": lay})
            if cat not in CATS: return self._send(400, {"error": "bad cat"})
            conf = read_conf(cat)
            slot, value = data.get("slot"), data.get("value", "")
            if slot not in CATS[cat]["slots"]: return self._send(400, {"error": "bad slot"})
            if value: conf[slot] = value          # "default" or a filename
            else: conf.pop(slot, None)             # unset
            write_conf(cat, conf)
            return self._send(200, {"ok": True, "conf": conf})
        return self._send(404, {"error": "not found"})

PAGE = r"""<!doctype html><html><head><meta charset="utf-8">
<title>Carpuride Media Studio</title><style>
*{box-sizing:border-box} body{font:14px/1.5 -apple-system,Segoe UI,sans-serif;margin:0;background:#0f1115;color:#e6e6e6}
header{padding:16px 24px;background:#161a22;border-bottom:1px solid #262b36}
header h1{margin:0;font-size:17px} header .sd{color:#8aa;font-size:12px;margin-top:4px;word-break:break-all}
main{max-width:980px;margin:0 auto;padding:24px}
.cat{background:#161a22;border:1px solid #262b36;border-radius:10px;margin-bottom:20px;overflow:hidden}
.cat h2{margin:0;padding:12px 16px;font-size:15px;background:#1b2029;border-bottom:1px solid #262b36}
.cat .fmt{color:#8aa;font-weight:400;font-size:12px;margin-left:8px}
.slot{display:flex;align-items:center;gap:12px;padding:10px 16px;border-bottom:1px solid #1e232c}
.slot:last-child{border-bottom:none}
.slot .name{width:130px;font-weight:600} .slot .name small{display:block;color:#c93;font-weight:400;font-size:11px}
select,button{font:inherit;background:#0f1115;color:#e6e6e6;border:1px solid #38414f;border-radius:6px;padding:6px 8px}
button{cursor:pointer} button:hover{border-color:#5a93ff}
.prev{margin-left:auto;display:flex;align-items:center;gap:10px}
.prev img{height:46px;border:1px solid #333;border-radius:4px;background:#222}
.badge{font-size:11px;padding:2px 7px;border-radius:10px} .ok{background:#13351f;color:#6fdc8c} .warn{background:#3a2a13;color:#f0b150}
.hint{color:#8aa;font-size:12px;padding:0 16px 12px}
</style></head><body>
<header><h1>Carpuride W904 — Media Studio</h1><div class="sd" id="sd"></div></header>
<main id="app">loading…</main>
<script>
const CATTITLE={sounds:"Sound effects",wallpapers:"Wallpapers",icons:"Tile icons"};
async function load(){
  const s=await (await fetch('/api/state')).json();
  document.getElementById('sd').textContent='SD root: '+s.sd_root;
  const app=document.getElementById('app'); app.innerHTML='';
  for(const cat of Object.keys(s.cats)){
    const c=s.cats[cat], box=document.createElement('div'); box.className='cat';
    let h='<h2>'+CATTITLE[cat]+'<span class="fmt">'+c.fmt+'</span></h2>';
    if(c.picker) h+='<div class="hint">'+c.picker+'</div>';
    box.innerHTML=h;
    for(const slot of c.slots){
      const row=document.createElement('div'); row.className='slot';
      const sel=c.sel[slot]||'';
      let opts='<option value="">(unset — keep stock)</option><option value="default"'+(sel==='default'?' selected':'')+'>default (restore stock)</option>';
      for(const f of c.files){ const label=f.name+(f.ok?'':'  ⚠ '+f.desc);
        opts+='<option value="'+f.name+'"'+(sel===f.name?' selected':'')+'>'+label+'</option>'; }
      const note=c.note[slot]?('<small>'+c.note[slot]+'</small>'):'';
      row.innerHTML='<div class="name">'+slot+note+'</div>'+
        '<select data-cat="'+cat+'" data-slot="'+slot+'">'+opts+'</select>'+
        '<button data-up="'+cat+'">＋ add file…</button>'+
        '<span class="prev" id="prev-'+cat+'-'+slot+'"></span>';
      box.appendChild(row);
    }
    app.appendChild(box);
  }
  // home-screen tiles show/hide (writes carpuride_layout.conf)
  if(s.layout){
    const c=s.layout, box=document.createElement('div'); box.className='cat';
    box.innerHTML='<h2>Home-screen tiles<span class="fmt">show / hide</span></h2>'+
      '<div class="hint">Hidden tiles disappear and the rest close up. Settings can\'t be hidden (it\'s the way back into the menus).</div>';
    for(const slot of c.slots){
      const protect=c.protect.includes(slot), sel=c.sel[slot]||'';
      let opts='<option value=""'+(sel===''?' selected':'')+'>firmware default</option>'+
               '<option value="show"'+(sel==='show'?' selected':'')+'>show</option>';
      if(!protect) opts+='<option value="hide"'+(sel==='hide'?' selected':'')+'>hide</option>';
      const row=document.createElement('div'); row.className='slot';
      row.innerHTML='<div class="name">'+slot+(protect?'<small>always visible</small>':'')+'</div>'+
        '<select data-cat="layout" data-slot="'+slot+'">'+opts+'</select>';
      box.appendChild(row);
    }
    app.appendChild(box);
  }
  // wire selects
  app.querySelectorAll('select').forEach(se=>se.onchange=async()=>{
    await fetch('/api/assign',{method:'POST',body:JSON.stringify(
      {cat:se.dataset.cat,slot:se.dataset.slot,value:se.value})});
    refreshPrev(se.dataset.cat,se.dataset.slot,se.value,s.cats[se.dataset.cat]);
  });
  // wire upload buttons
  app.querySelectorAll('button[data-up]').forEach(b=>b.onclick=()=>{
    const cat=b.dataset.up, inp=document.createElement('input'); inp.type='file';
    inp.accept=s.cats[cat].ext;
    inp.onchange=async()=>{const f=inp.files[0]; if(!f)return;
      await fetch('/api/upload?cat='+cat+'&name='+encodeURIComponent(f.name),
        {method:'POST',body:f}); load(); };
    inp.click();
  });
  // initial previews
  for(const cat of Object.keys(s.cats)) for(const slot of s.cats[cat].slots)
    refreshPrev(cat,slot,s.cats[cat].sel[slot],s.cats[cat]);
}
function refreshPrev(cat,slot,val,c){
  const el=document.getElementById('prev-'+cat+'-'+slot); if(!el)return; el.innerHTML='';
  if(!val||val==='default'){ if(val==='default') el.innerHTML='<span class="badge warn">stock</span>'; return;}
  const meta=c.files.find(f=>f.name===val);
  if(meta) el.innerHTML='<span class="badge '+(meta.ok?'ok':'warn')+'">'+meta.desc+'</span>';
  const url='/api/file?cat='+cat+'&name='+encodeURIComponent(val);
  if(cat==='sounds'){ const a=document.createElement('audio'); a.controls=true; a.src=url; a.style.height='32px'; el.appendChild(a);}
  else { const img=document.createElement('img'); img.src=url; el.appendChild(img);}
}
load();
</script></body></html>"""

if __name__ == "__main__":
    if SD_ROOT is None:                       # launched with no path -> ask via dialog
        SD_ROOT = pick_folder()
    if not SD_ROOT:
        print("No folder selected — nothing to do.")
        sys.exit(0)
    SD_ROOT = os.path.abspath(SD_ROOT)
    if not os.path.isdir(SD_ROOT):
        print(f"Not a folder: {SD_ROOT}"); sys.exit(1)
    url = f"http://127.0.0.1:{PORT}/"
    print("=" * 60)
    print("  Carpuride Media Studio")
    print(f"  SD / media folder : {SD_ROOT}")
    print(f"  Open in browser   : {url}")
    print("  (a browser tab should open automatically)")
    print("  To quit: close this window.")
    print("=" * 60)
    try: webbrowser.open(url)
    except Exception: pass
    try:
        ThreadingHTTPServer(("127.0.0.1", PORT), H).serve_forever()
    except KeyboardInterrupt:
        print("\nbye")
