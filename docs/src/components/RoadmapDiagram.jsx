import React, {useId} from 'react';

const palette = {
  platform: ['#dbeafe', '#1d4ed8'],
  legacy: ['#ffedd5', '#9a3412'],
  core: ['#dcfce7', '#166534'],
  api: ['#ede9fe', '#6d28d9'],
  config: ['#cffafe', '#155e75'],
  command: ['#e2e8f0', '#334155'],
  editor: ['#fce7f3', '#9d174d'],
  neutral: ['#f1f5f9', '#475569'],
};

// Coordinates are in SVG viewBox units. An edge points from a consumer to
// a dependency (or, in lifecycle diagrams, to the next operation).
const node = (id, x, y, w, h, type, title, ...details) =>
  ({id, x, y, w, h, type, title, details});
const edge = (points, label, lx, ly) => ({points, label, lx, ly});
const group = (x, y, w, h, label) => ({x, y, w, h, label});
const jar = (h) => group(12, 8, 876, h - 16, 'Spigot distribution — one plugin JAR');
const platform = (y = 50) => node('spigot', 310, y, 280, 66, 'platform', 'Spigot', 'Bootstrap and platform integration');
const core = (y, modern = false) => node('core', 310, y, 280, 66, 'core', modern ? 'Modern Core' : 'Core', modern ? 'Managers, resolution, events, cache' : 'Existing engine and storage');
const api = (y) => node('api', 310, y, 280, 66, 'api', 'PexApi', 'Stable public contracts');
const legacy = (y) => node('legacy', 35, y, 240, 66, 'legacy', 'LegacyApiAdapter', 'Original PEX API facade');
const config = (y) => node('config', 625, y, 240, 66, 'config', 'Configuration', 'Schemas, validation, migrations');
const commands = (y) => node('commands', 625, y, 240, 66, 'command', 'Commands', 'Legacy grammar; modern handlers');
const diagrams = {
  baseline: {
    height: 280, title: '1.23.x — monolithic plugin',
    description: 'One deployable plugin contains platform, legacy API, commands, permission engine, configuration and storage.',
    groups: [jar(280)],
    nodes: [
      node('mono', 300, 42, 300, 54, 'neutral', 'PermissionsExPlus', 'Single Maven project'),
      ...[
        ['platform','Bukkit / Spigot'], ['legacy','Legacy PEX API'], ['command','Commands'],
        ['core','Permission engine'], ['config','Configuration'], ['core','Storage and cache'],
      ].map(([type,title], i) => node('part'+i, 42+(i%3)*277, 112+Math.floor(i/3)*72, 262, 56, type, title)),
    ], edges: [],
  },
  decouple: {
    height: 354, title: '1.24.0 — extract Core and PexApi',
    description: 'Spigot retains original binary-compatible classes and delegates to Core, which implements PexApi. All three are packaged together.',
    groups: [jar(354)],
    nodes: [node('spigot',310,48,280,76,'platform','Spigot','Platform hooks and legacy API facade','Original ru.tehkode classes'),core(159),api(260)],
    edges: [edge([[450,124],[450,159]],'delegates',463,147),edge([[450,225],[450,260]],'implements',463,248)],
  },
  adapter: {
    height: 350, title: '1.25.0 — isolate the legacy API',
    description: 'Spigot wires Core and the bundled LegacyApiAdapter. Core implements PexApi; the adapter consumes the API without depending on Core internals.',
    groups: [jar(350)],
    nodes: [platform(),legacy(160),core(160),api(260)],
    edges: [edge([[450,116],[450,160]]),edge([[310,83],[155,83],[155,160]],'wires',165,76),edge([[155,226],[155,293],[310,293]],'uses',165,286),edge([[450,226],[450,260]],'implements',463,248)],
  },
  storage: {
    height: 350, title: '1.26.0 — storage infrastructure',
    description: 'Core modernises persistence and connection lifecycle. The original config.yml and permission data formats remain unchanged; no separate Configuration module yet.',
    groups: [jar(350)],
    nodes: [platform(),legacy(160),node('core',310,160,280,66,'core','Core','Storage SPI and resource lifecycle'),node('settings',625,160,240,66,'neutral','Legacy config.yml','Existing settings and layout'),api(260)],
    edges: [edge([[450,116],[450,160]]),edge([[310,83],[155,83],[155,160]]),edge([[590,193],[625,193]]),edge([[155,226],[155,293],[310,293]]),edge([[450,226],[450,260]])],
  },
  configuration: {
    height: 432, title: '1.29.0 — complete configuration overhaul',
    description: 'The new Configuration module owns typed settings, schemas, versioning and migrations. All six Maven modules remain bundled in one Spigot JAR; the active configuration format changes and embedded H2 becomes the fresh-install default. The logical permission model is unchanged.',
    groups: [jar(432)],
    nodes: [platform(),legacy(160),core(160,true),commands(160),config(260),api(350)],
    edges: [
      edge([[450,116],[450,160]]),edge([[310,83],[155,83],[155,160]]),edge([[590,83],[745,83],[745,160]]),
      edge([[155,226],[155,383],[310,383]]),edge([[450,226],[450,350]],'implements',463,337),
      edge([[745,226],[745,242],[610,242],[610,383],[590,383]]),
      edge([[590,193],[600,193],[600,293],[625,293]]),
    ],
  },
  configSplit: {
    height: 330, title: '1.29.0 — configuration layout split',
    description: 'First intentional divergence: migrate the original config.yml into global, subsystem and platform-specific files. The configuration-only migration preserves existing permission data and backend selection. The Configuration module centrally controls the layout and document schemas.',
    nodes: [
      node('legacy',25,24,260,70,'legacy','Legacy config.yml','Original monolithic settings','Preserved through 1.28.x'),
      node('manager',320,24,260,70,'config','Configuration module','Layout and schema registry','Recoverable migration'),
      node('data',615,24,260,70,'core','Permission data','Existing YAML / SQL / H2','Unchanged'),
      ...[
        'config.yml (global)','storage.yml','engine.yml','cache.yml','logging.yml','compatibility.yml',
        'platform/spigot.yml',
      ].map((t,i)=>node('file'+i,25+(i%3)*295,135+Math.floor(i/3)*58,260,44,'config',t)),
    ],
    edges: [
      edge([[285,59],[320,59]],'migrate',288,49),
      edge([[450,94],[450,118],[155,118],[155,135]]),
      edge([[450,118],[450,135]]),edge([[450,118],[745,118],[745,135]]),
    ],
  },
  migration: {
    height: 290, title: 'Configuration migration lifecycle',
    description: 'Detect the legacy layout, reject unsupported input, preserve a backup, stage the complete file set, validate individual schemas and cross-file constraints, then commit using a recoverable migration journal. Failed or interrupted migrations preserve or restore the original.',
    nodes: [
      node('read',25,28,245,64,'config','Read and detect','Legacy or versioned settings'),
      node('backup',327,28,245,64,'config','Back up original','Check supported schema'),
      node('migrate',629,28,245,64,'config','Stage new file set','Ordered schema migrations'),
      node('validate',629,150,245,64,'config','Validate result','Schema and semantic rules'),
      node('save',327,150,245,64,'core','Commit safely','Journal / recovery'),
      node('failure',25,150,245,64,'legacy','Abort with diagnostics','Original remains intact'),
    ],
    edges: [
      edge([[270,60],[327,60]]),edge([[572,60],[629,60]]),edge([[751,92],[751,150]]),
      edge([[629,182],[572,182]],'valid',585,174),
      edge([[751,214],[751,255],[147,255],[147,214]],'invalid or migration fails',380,248),
      edge([[147,92],[147,150]],'unsupported',159,123),
    ],
  },
  h2Migration: {
    height: 392, title: '1.29.0 — H2 default and optional storage migration',
    description: 'New installations initialise persistent embedded H2. Existing installations keep their active backend. An explicitly authorised YAML-to-H2 migration backs up, imports and verifies data before activating H2; failure retains the original backend.',
    nodes: [
      node('fresh',25,20,260,64,'platform','Fresh installation','No existing permission data'),
      node('existing',320,20,260,64,'legacy','Existing installation','Preserve selected backend'),
      node('other',615,20,260,64,'core','Existing H2 / SQL','Retain settings and data'),
      node('new',25,120,260,64,'core','Initialise embedded H2','Persistent file-based database'),
      node('yaml',320,120,260,64,'legacy','Existing YAML','Remain on YAML by default'),
      node('backup',615,120,260,64,'config','Explicit migration','Quiesce writes and back up'),
      node('failure',25,225,260,64,'legacy','Abort safely','Keep YAML active'),
      node('verify',320,225,260,64,'core','Import and verify H2','Compare effective permissions'),
      node('stage',615,225,260,64,'core','Stage H2 database','Never overwrite live data'),
      node('commit',320,320,260,56,'core','Activate verified H2','Keep original YAML backup'),
    ],
    edges: [
      edge([[155,84],[155,120]]),edge([[580,52],[615,52]]),
      edge([[450,84],[450,120]]),edge([[580,152],[615,152]],'opt in',582,143),
      edge([[745,184],[745,225]]),edge([[615,257],[580,257]]),
      edge([[320,257],[285,257]],'fail',286,248),
      edge([[450,289],[450,320]],'pass',463,308),
    ],
  },
  commands: {
    height: 350, title: '1.27.0 — shared command infrastructure',
    description: 'Spigot registers commands and wires Core and compatibility facades. Commands and LegacyApiAdapter consume PexApi. The original configuration implementation and file layout remain unchanged.',
    groups: [jar(350)],
    nodes: [platform(),legacy(160),core(160),commands(160),api(260)],
    edges: [
      edge([[450,116],[450,160]]),edge([[310,83],[155,83],[155,160]]),edge([[590,83],[745,83],[745,160]]),
      edge([[155,226],[155,293],[310,293]]),edge([[450,226],[450,260]],'implements',463,248),
      edge([[745,226],[745,293],[590,293]]),
    ],
  },
  commandFlow: {
    height: 220, title: 'One grammar, one execution path',
    description: 'Legacy command syntax is parsed, authorised and validated before invoking the public API and Core. Help and completion derive from the same command metadata.',
    nodes: [
      node('input',22,23,260,63,'platform','/pex user Steve group add Admin','Player or console'),
      node('parser',320,23,260,63,'command','Command registry and parser','Arguments, aliases and metadata'),
      node('auth',618,23,260,63,'command','Authorise and validate','Sender, target and scope'),
      node('help',22,140,260,63,'command','Help and tab completion','Generated from metadata'),
      node('handler',320,140,260,63,'api','Shared operation via PexApi','Add user to group'),
      node('core',618,140,260,63,'core','Core','Persist, invalidate, notify'),
    ],
    edges: [edge([[282,54],[320,54]]),edge([[580,54],[618,54]]),edge([[748,86],[748,111],[450,111],[450,140]]),edge([[320,70],[300,70],[300,171],[282,171]]),edge([[580,171],[618,171]])],
  },
  modernCore: {
    height: 365, title: '1.28.0 — modern Core internals',
    description: 'Legacy and command facades keep consuming PexApi. Core implements it using specialised managers, a resolver, cache, persistence, events and concurrency services. The original configuration implementation and config.yml remain in place; the dedicated Configuration module arrives in 1.29.0.',
    groups: [group(12,126,876,153,'Core internals — platform independent')],
    nodes: [
      node('legacy',25,16,260,64,'legacy','LegacyApiAdapter','Compatibility facade'),
      node('cmd',320,16,260,64,'command','Commands','Existing syntax'),
      node('api',615,16,260,64,'api','PexApi','Public contract'),
      ...[
        'User / group managers','Permission resolver','Cache and invalidation',
        'Storage and transactions','Events and concurrency','Platform service ports',
      ].map((t,i)=>node('c'+i,30+(i%3)*282,156+Math.floor(i/3)*55,276,48,'core',t)),
      node('config',320,296,260,56,'neutral','Legacy config.yml','Original layout retained'),
    ],
    edges: [edge([[155,16],[155,5],[745,5],[745,16]]),edge([[580,48],[615,48]]),edge([[745,126],[745,80]],'implements',758,108),edge([[450,279],[450,296]])],
  },
  platforms: {
    height: 292, title: '1.30.0 — independent platform distributions',
    description: 'Each platform artifact embeds its own copy of shared Commands, Core, Configuration and PexApi and starts with the split configuration layout and H2 fresh-install default. Only Spigot includes the legacy Bukkit API adapter. Additional platform selection is proposed.',
    groups: [
      group(12,12,280,268,'Spigot JAR'),
      group(310,12,280,268,'Velocity JAR (candidate)'),
      group(608,12,280,268,'Other platform JAR (candidate)'),
    ],
    nodes: [
      ...[25,323,621].flatMap((x,i)=>[
        node('p'+i,x,45,254,46,'platform',['Spigot','Velocity','BungeeCord / Sponge'][i]),
        ...(i===0?[node('l',x,100,254,44,'legacy','LegacyApiAdapter')]:[]),
        node('common'+i,x,154,254,106,'core','Common modules','Commands and Core','Configuration and PexApi'),
      ]),
    ],
    edges: [
      edge([[152,91],[152,100]]),edge([[152,144],[152,154]]),
      edge([[450,91],[450,154]]),edge([[748,91],[748,154]]),
    ],
  },
  editors: {
    height: 380, title: '1.31.0 — management interfaces',
    description: 'Web and inventory interfaces use shared editing operations and authorised change sets; commands and legacy API keep using the same PexApi and Core. No editor writes storage directly.',
    nodes: [
      node('browser',25,15,260,60,'editor','Browser application','Temporary editing session'),
      node('gui',320,15,260,60,'editor','In-game GUI','Spigot inventory interface'),
      node('cmd',615,15,260,60,'command','Commands','Existing PEX syntax'),
      node('web',25,105,260,60,'editor','WebEditor bridge','Session and transport'),
      node('edit',320,105,260,60,'editor','EditorCommon','Change sets and validation'),
      node('legacy',615,105,260,60,'legacy','LegacyApiAdapter','Spigot only'),
      api(205),core(300,true),
    ],
    edges: [
      edge([[155,75],[155,105]]),edge([[285,135],[320,135]]),edge([[450,75],[450,105]]),
      edge([[450,165],[450,205]]),edge([[875,45],[889,45],[889,238],[590,238]]),
      edge([[745,165],[745,228],[590,228]]),edge([[450,300],[450,271]],'implements',463,289),
    ],
  },
  overhaul: {
    height: 405, title: '2.0.0 — next-generation permission model',
    description: 'Platform, command, editor and compatibility surfaces consume stable public contracts. A new API generation may be additive or explicitly versioned. Core implements contextual resolution, immutable snapshots and modifiers. Legacy behavior is translated by adapters.',
    nodes: [
      node('platform',25,18,260,60,'platform','Platform implementations','Spigot and selected platforms'),
      node('commands',320,18,260,60,'command','Commands and editors','Management interfaces'),
      node('legacy',615,18,260,60,'legacy','Compatibility adapters','Legacy API; command adapter if needed'),
      node('api',200,127,500,70,'api','PexApi — stable contracts / new generation','Contextual nodes, snapshots, modifiers','Explicit API compatibility strategy'),
      node('core',200,244,500,72,'core','Next-generation Core','Context resolution, entity lifecycle, cache','Storage, events and synchronisation'),
      node('config',25,342,400,48,'config','Configuration migrations'),
      node('data',475,342,400,48,'core','Permission data migration and verification'),
    ],
    edges: [
      edge([[155,78],[155,109],[300,109],[300,127]]),edge([[450,78],[450,127]]),
      edge([[745,78],[745,109],[600,109],[600,127]]),
      edge([[450,244],[450,197]],'implements',463,224),
      edge([[300,316],[300,342]]),edge([[600,316],[600,342]]),
    ],
  },
  docs: {
    height: 316, title: 'Documentation build and release pipeline',
    description: 'API sources, configuration schemas, command metadata, tests and release notes feed build-time generation; Docusaurus builds and validates the website before authorised deployment.',
    nodes: [
      ...[['api','PexApi / legacy API','Javadoc'],['config','Configuration','Schemas and migrations'],['command','Commands','Syntax and permissions'],['platform','CI and Git releases','Compatibility and changelog']].map(([type,t,d],i)=>node('d'+i,12+i*222,12,210,62,type,t,d)),
      node('gen',200,113,500,53,'core','Build-time documentation generator','No runtime dependency'),
      node('site',200,205,500,53,'platform','Docusaurus build','Guides, roadmap and versioned references'),
      node('deploy',310,275,280,35,'neutral','Publish after checks pass'),
    ],
    edges: [
      ...[117,339,561,783].map(x=>edge([[x,74],[x,94],[450,94],[450,113]])),
      edge([[450,166],[450,205]]),edge([[450,258],[450,275]]),
    ],
  },
};

export default function RoadmapDiagram({name}) {
  const id = useId().replace(/:/g, '');
  const diagram = diagrams[name];
  if (!diagram) throw new Error('Unknown roadmap diagram: ' + name);
  const {height, title, description, nodes, edges, groups = []} = diagram;
  return (
    <figure style={{margin: '1.25rem 0'}}>
      <div style={{overflowX: 'auto', border: '1px solid var(--ifm-color-emphasis-300)', borderRadius: 8, padding: 8}}>
        <svg viewBox={`0 0 900 ${height}`} role="img" aria-labelledby={id+'-title '+id+'-desc'}
          style={{display: 'block', width: '100%', minWidth: 660, height: 'auto', fontFamily: 'var(--ifm-font-family-base)'}}>
          <title id={id+'-title'}>{title}</title>
          <desc id={id+'-desc'}>{description}</desc>
          <defs>
            <marker id={id+'-arrow'} viewBox="0 0 10 10" refX="9" refY="5" markerWidth="7" markerHeight="7" orient="auto-start-reverse">
              <path d="M0 0L10 5L0 10Z" fill="var(--ifm-font-color-base)" />
            </marker>
          </defs>
          {groups.map((g,i)=><g key={i}>
            <rect x={g.x} y={g.y} width={g.w} height={g.h} rx="9" fill="none" stroke="var(--ifm-color-emphasis-500)" strokeDasharray="6 4"/>
            <text x={g.x+g.w/2} y={g.y+19} textAnchor="middle" fontSize="13" fill="var(--ifm-font-color-base)">{g.label}</text>
          </g>)}
          {edges.map((e,i)=><g key={i}>
            <polyline points={e.points.map(p=>p.join(',')).join(' ')} fill="none" stroke="var(--ifm-font-color-base)" strokeWidth="1.5" markerEnd={`url(#${id}-arrow)`}/>
            {e.label && <text x={e.lx} y={e.ly} fontSize="12" fill="var(--ifm-font-color-base)">{e.label}</text>}
          </g>)}
          {nodes.map(n=>{
            const [fill,stroke]=palette[n.type];
            const start=n.y+n.h/2-(n.details.length*9)+5;
            return <g key={n.id}>
              <rect x={n.x} y={n.y} width={n.w} height={n.h} rx="7" fill={fill} stroke={stroke} strokeWidth="1.5"/>
              <text x={n.x+n.w/2} y={start} textAnchor="middle" fontSize="15" fontWeight="600" fill="#172033">{n.title}</text>
              {n.details.map((d,i)=><text key={i} x={n.x+n.w/2} y={start+17*(i+1)} textAnchor="middle" fontSize="12" fill="#334155">{d}</text>)}
            </g>;
          })}
        </svg>
      </div>
      <figcaption style={{fontSize: '0.9rem', color: 'var(--ifm-color-emphasis-700)', marginTop: 8}}>{description}</figcaption>
    </figure>
  );
}
