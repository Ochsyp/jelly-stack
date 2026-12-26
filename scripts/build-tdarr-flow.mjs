// Writes examples/tdarr/one-format.json, the flow for Tdarr's import, from the steps in
// examples/tdarr/one-format/. With --check it writes nothing and fails when the file is out of date.
import { readFileSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const examples = join(dirname(dirname(fileURLToPath(import.meta.url))), 'examples', 'tdarr');
const target = join(examples, 'one-format.json');

const file = (name) => readFileSync(join(examples, 'one-format', name), 'utf8');

// Tdarr runs each step as a file of its own, so what a step takes from measure.js is written into it.
const step = (name) => {
  const code = file(name).replace(/^const (\{.*\}) = require\('\.\/measure'\);\n/m, (_, names) => {
    const shared = file('measure.js').replace(/\nmodule\.exports = .*\n$/, '');
    return `const ${names} = (() => {\n${shared.trimEnd()}\nreturn ${names};\n})();\n`;
  });
  // Tdarr would take it for the start of a variable.
  if (code.includes('{{')) throw new Error(`${name} holds two opening braces in a row`);
  return { pluginName: 'customFunction', inputsDB: { code } };
};

const nodes = [
  ['start', 'Start with the file', { pluginName: 'inputFile' }],
  ['leftovers', 'Put back subtitle files an interrupted job left behind', step('put-back.js')],
  ['decide', 'Decide what this file needs', step('decide.js')],
  ['convert', 'Convert it in one run', { pluginName: 'ffmpegCommandExecute' }],
  ['check', 'Check the result against the source', step('check-result.js')],
  ['aside', 'Set the subtitle files beside the video aside', step('set-aside.js')],
  ['replace', 'Replace the source with the result', { pluginName: 'replaceOriginalFile' }],
  ['back', 'Tell Sonarr or Radarr, then put the subtitle files back', step('put-back.js')],
  ['error', 'When a step fails', { pluginName: 'onFlowError' }],
  ['errorback', 'Put the subtitle files back after the failure', step('put-back.js')],
  ['fail', 'Mark the job as failed', { pluginName: 'failFlow', inputsDB: { reason: 'See the first error in this report' } }],
];
const chains = [
  ['start', 'leftovers', 'decide', 'convert', 'check', 'aside', 'replace', 'back'],
  ['error', 'errorback', 'fail'],
];

const flow = {
  _id: 'oneformat',
  name: 'One format for every device',
  description: 'MP4 with H.264, at most 1080p, normal colours, AAC sound at one loudness, English before German.',
  tags: '',
  flowPlugins: nodes.map(([id, name, plugin]) => {
    const column = chains.findIndex((c) => c.includes(id));
    return {
      name,
      sourceRepo: 'Community',
      version: '1.0.0',
      ...plugin,
      fpEnabled: true,
      id,
      position: { x: 400 + column * 400, y: 100 + chains[column].indexOf(id) * 100 },
    };
  }),
  flowEdges: chains.flatMap((c) => c.slice(1).map((to, i) => ({
    source: c[i], sourceHandle: '1', target: to, targetHandle: null, id: `${c[i]}-${to}`,
  }))),
};

const text = `${JSON.stringify(flow, null, 2)}\n`;
if (process.argv.includes('--check')) {
  if (readFileSync(target, 'utf8') !== text) {
    console.error('examples/tdarr/one-format.json is out of date: node scripts/build-tdarr-flow.mjs');
    process.exit(1);
  }
} else {
  writeFileSync(target, text);
}
