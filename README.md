# Tree Viewer

A WebView2 window that shows the data of `Tree.au3` as a 3D scene, and lets you edit it.

The AutoIt side owns the model. The nodes are the AutoItObject nodes `Tree.au3` builds, with `Data`
and `Children` and nothing else, so nothing is stored twice: the page asks for an operation, the host
applies it to the objects, and pushes the whole tree back as one JSON payload. The scene is plain SVG
with a hand-written perspective projection, so there is no library to download and nothing to install
besides the runtime below.

![The demo tree](tree_viewer.png)

## Run it

1. AutoIt 3.3.16 or newer (this was written and tested on 3.3.16.1, 32 bit).
2. The WebView2 Runtime, which is already on Windows 11 and on most Windows 10 machines. The UDF finds
   it by itself; no DLL has to be copied next to the script.
3. Keep the six files of this folder together and run `Tree_viewer.au3`.

The window opens on the demo tree: the United States, its four census regions, nine states, thirteen
counties and thirteen cities. 41 nodes, 5 levels.

## The panel

| Control | What it does |
|---|---|
| Add child | hangs a new node under the selected one, using the text in the field |
| Rename | writes over the data of the selected node |
| Delete subtree | removes the node and everything below it; it asks first, by clicking twice |
| Save | writes `tree_data.txt`, one record per line: `id`, `parent`, percent-encoded data |
| Reload | reads that file back, and refuses a file that is not a valid tree |
| New | one root and nothing else |
| Fit to screen | zooms so the whole tree sits on the part of the stage the panel does not cover |
| Auto-orbit / Show labels | the slow turn, and the names under the spheres |

In the scene: drag to orbit, wheel to zoom, click a node to select it, double-click to face it.
Enter applies the field, Esc clears it.

## Proving it without looking

Three modes, each writing a log next to the script:

```
AutoIt3.exe Tree_viewer.au3 --selftest    27 assertions on the model, the file, the wire format
AutoIt3.exe Tree_viewer.au3 --probe       14 checks against the real page
AutoIt3.exe Tree_viewer.au3 --shot        writes tree_viewer.png using the runtime's own capture
```

`--selftest` needs no window. It covers add, rename, delete with its subtree, an unknown id, an empty
name, a save and a reload, accents and the separator character inside a name, and six kinds of broken
file it refuses instead of half-building a tree.

`--probe` opens the real window and reads the numbers back from the rendered scene, so a page that
painted nothing cannot pass. Every operation goes the way a click sends it: postMessage, handler,
queue, model, push. It compares the page with the model instead of repeating fixed numbers, so
changing the demo data cannot quietly break the proof.

```
passed=27 failed=0     (selftest)
passed=14 failed=0     (probe)
```

## Files

| File | What it is |
|---|---|
| `Tree_viewer.au3` | the host: model, CRUD, file, WebView2, the three proof modes |
| `tree_viewer.html` | the page: layout, panel, styles |
| `tree3d.js` | the scene: projection, layout, animation, the `TV` API the host calls |
| `Tree.au3` | the tree of nodes, from the GeeksforGeeks article that the original post credits |
| `AutoItObject.au3` | v1.2.8.3, the AutoItObject-Team, Artistic License 2.0 |
| `WebView2.au3` | the WebView2 UDF, version 0.10.1 |

Opened on its own, `tree_viewer.html` draws the same tree in a browser, so the scene can be looked at
without the AutoIt side; editing needs the host and says so.

## Known limits

- The tree is drawn from one JSON push per change. A tree of thousands of nodes would want a diff
  instead, and the file format keeps every record on one line, so a name cannot contain a newline.
- The 3D is a projection of spheres, not lighting, shadows or picking by ray. Overlap is handled by
  fading with depth and by the orbit, not by occlusion queries.
