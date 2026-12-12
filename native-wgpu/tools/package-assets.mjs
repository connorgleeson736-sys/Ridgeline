// Build-time extraction only. The APK contains JSON/data, never this JS runtime.
import {execFileSync} from 'node:child_process';import fs from 'node:fs';import path from 'node:path';import vm from 'node:vm';import crypto from 'node:crypto';
const root=path.resolve(import.meta.dirname,'../..'),out=path.join(root,'native-wgpu/android/app/src/main/assets');fs.mkdirSync(out,{recursive:true});
const load=name=>{const c={};vm.runInNewContext(fs.readFileSync(path.join(root,'public',name),'utf8'),c);return c;};
const gap=load('gap-imagery-atlas.js').RidgeGapAtlas,south=load('south-overviews.js').RidgeSouthOverviews;
if(Object.values(gap.entries).some(e=>!e.vector))throw Error('Non-vector gap atlas requires legacy mask support');
const catalog=JSON.parse(fs.readFileSync(path.join(root,'capacitor/overview-catalog.json'),'utf8'));
const overview={...catalog,tiles:{...catalog.tiles},coarse:{}};const copied=new Set();
// The North Island (tools/overviews/north_island.py): its tiles, and the shared
// coordinates over Cook Strait and the whole country, replace the South Island's.
const north=JSON.parse(fs.readFileSync(path.join(root,'native-wgpu/assets/overviews/north-island.json'),'utf8'));
fs.rmSync(path.join(out,'assets/south-overviews-v1'),{recursive:true,force:true});fs.rmSync(path.join(out,'assets/nz-overviews-v1'),{recursive:true,force:true});
for(const [key,entry]of Object.entries(south.tiles)){
 if(+key.split('/')[0]>8||north.coarse[key])continue;
 const select=row=>{if(!row?.url)return null;const name=row.url.replace(/^\//,'');if(!/^assets\/south-overviews-v1\/[a-f0-9]+\.webp$/.test(name))throw Error('Invalid overview path');const dest=path.join(out,name);fs.mkdirSync(path.dirname(dest),{recursive:true});fs.copyFileSync(path.join(root,'public',name),dest);copied.add(name);return name;};
 const raw=select(entry.raw||entry),natural=select(entry.natural||entry);if(raw&&natural)overview.coarse[key]={raw,natural};
}
for(const [key,entry]of Object.entries(north.coarse)){const row={};
 for(const mode of ['raw','natural']){const name=entry[mode];if(!/^assets\/nz-overviews-v1\/[a-f0-9]{24}\.webp$/.test(name))throw Error('Invalid overview path');
  const dest=path.join(out,name);fs.mkdirSync(path.dirname(dest),{recursive:true});fs.copyFileSync(path.join(root,'native-wgpu/assets/overviews',name.replace(/^assets\//,'')),dest);copied.add(name);row[mode]=name;}
 overview.coarse[key]=row;}
Object.assign(overview.tiles,north.tiles);overview.files=[...catalog.files,...north.files];
// Capacitor0.18 explicitly excludes website-only Cook substitutions.
fs.rmSync(path.join(out,'assets/cook-reference-v1'),{recursive:true,force:true});
// Gap imagery: the lossless WebP copy of each PNG (tools/gap-webp.py, the same
// pixels in about 60% of the bytes) where there is one, else the PNG itself.
fs.rmSync(path.join(out,'assets/gap-imagery-v4'),{recursive:true,force:true});
const gapWebp=path.join(root,'native-wgpu/assets/gap-imagery');let gapPng=0;
for(const entry of Object.values(gap.coarse||{})){const name=entry.url?.replace(/^\//,'');if(!name?.startsWith('assets/'))continue;
 const webp=path.join(gapWebp,path.basename(name).replace(/\.png$/,'.webp'));
 const use=name.endsWith('.png')&&fs.existsSync(webp);if(!use)gapPng++;
 const packaged=use?name.replace(/\.png$/,'.webp'):name;const dest=path.join(out,packaged);fs.mkdirSync(path.dirname(dest),{recursive:true});
 fs.copyFileSync(use?webp:path.join(root,'public',name),dest);entry.url='/'+packaged;}
if(gapPng)console.warn(`${gapPng} gap images bundled as PNG: run native-wgpu/tools/gap-webp.py`);
fs.writeFileSync(path.join(out,'gap-atlas.json'),JSON.stringify(gap));
const full=process.env.RIDGELINE_BUNDLE_OVERVIEWS!=='0';
const packOutput=path.join(out,'overview-packs');fs.rmSync(packOutput,{recursive:true,force:true});
overview.archives={};
if(full){const source=process.env.RIDGELINE_OVERVIEW_ZIPS||path.join(root,'overview-packs');
 overview.archives=JSON.parse(execFileSync('python3',[path.join(root,'native-wgpu/tools/package-archives.py'),source,packOutput],{encoding:'utf8',maxBuffer:1024*1024}));
}
fs.writeFileSync(path.join(out,'overview-index.json'),JSON.stringify(overview));
// Every pack the app can stream or keep offline: the South Island's six and the North Island's.
const archiveList=JSON.parse(fs.readFileSync(path.join(root,'native-wgpu/overview-archives.json'),'utf8'));
archiveList.files=[...archiveList.files,...north.archives];fs.writeFileSync(path.join(out,'overview-archives.json'),JSON.stringify(archiveList,null,2)+'\n');
console.log(JSON.stringify({full,packCount:full?catalog.files.length:0,coarseImages:copied.size,gapEntries:Object.keys(gap.entries).length,overviewCoordinates:Object.keys(overview.tiles).length,northIsland:north.coordinates}));

// LINZ's aerial shading corrections (website/tools/shade-corrections.py): their
// index, and the blocks to zoom 9 bundled (NativeImagery SHADE_BUNDLED); finer
// ones are fetched from the overview host.
fs.copyFileSync(path.join(root,'website/data/shade-index.json'),path.join(out,'shade-index.json'));
fs.rmSync(path.join(out,'shade'),{recursive:true,force:true});
fs.cpSync(path.join(root,'native-wgpu/assets/shade'),path.join(out,'shade'),{recursive:true});

// Retain the notice for algorithms adapted from the reference MapLibre engine.
fs.mkdirSync(path.join(out,'licenses'),{recursive:true});
fs.copyFileSync(path.join(root,'native-wgpu/licenses/maplibre-gl-js.txt'),path.join(out,'licenses/maplibre-gl-js.txt'));

// Data-only Capacitor layer policy and exact original source boundary. No JS engine in APK.
const layerContext=load('topographic-overlays.js');
fs.writeFileSync(path.join(out,'topography-style.json'),JSON.stringify(layerContext.RidgeTopography.layers()));
const boundaryMeta=load('imagery-boundary-data.js').RidgeImageryBoundaryData;
fs.copyFileSync(path.join(root,'public',boundaryMeta.url.replace(/^\//,'')),path.join(out,'imagery-boundary.geojson'));

// Match the Capacitor map's Open Sans regular/bold glyph design. The variable
// font is used only while generating the native cached atlas on its worker.
fs.mkdirSync(path.join(out,'fonts'),{recursive:true});
fs.copyFileSync(path.join(root,'native-wgpu/assets/fonts/OpenSans.ttf'),path.join(out,'fonts/OpenSans.ttf'));
fs.copyFileSync(path.join(root,'native-wgpu/assets/fonts/OFL.txt'),path.join(out,'licenses/OpenSans-OFL.txt'));
// DOC's own summaries for the track and hut sheets, offline and before DOC answers:
// each walk's (its page's introduction, tools/walk-pages.mjs) by its id, and each hut's
// (its page's lead, tools/hut-pages.mjs) with its point and name, as
// {walks:{guid:text}, huts:[[lon,lat,name,text]]}. DOC content, CC BY 4.0.
{const zlib=await import('node:zlib');const site=path.join(root,'website/data');
 const walkPages=path.join(site,'walk-pages.json.gz'),seo=path.join(site,'seo-data.json.gz'),hutPages=path.join(site,'hut-pages.json');
 const walks={},huts=[];
 if(fs.existsSync(walkPages))for(const [g,p]of Object.entries(JSON.parse(zlib.gunzipSync(fs.readFileSync(walkPages)))))if(p?.o?.intro)walks[g]=p.o.intro;
 if(fs.existsSync(seo)&&fs.existsSync(hutPages)){const pages=JSON.parse(fs.readFileSync(hutPages,'utf8'));
  for(const h of JSON.parse(zlib.gunzipSync(fs.readFileSync(seo))).huts){const id=/\/link\/([0-9a-fA-F]{32})\./.exec(h.link||'')?.[1]?.toLowerCase();const t=id&&pages[id];
   if(t&&Array.isArray(h.point))huts.push([+h.point[0].toFixed(5),+h.point[1].toFixed(5),h.name,t]);}}
 fs.writeFileSync(path.join(out,'doc-summaries.json'),JSON.stringify({walks,huts}));}
