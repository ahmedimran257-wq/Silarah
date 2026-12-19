// Run after flutter test tool/capture_member_tour_test.dart.
// Use the project's existing Sharp installation. Keep the allowlist explicit
// so a device screenshot in the QA directory can never be picked up by a glob.
const fs = require('node:fs');
const path = require('node:path');
const sharp = require('../admin/node_modules/sharp');

const source = path.join(__dirname, '../build/qa/tour');
const output = path.join(__dirname, '../site/assets/tour-53100');

async function encode() {
  fs.mkdirSync(output, { recursive: true });
  for (const language of ['en', 'hi', 'ur']) {
    for (const screen of ['questions', 'introduction', 'bio', 'biodata']) {
      const name = language + '-' + screen;
      const file = sharp(path.join(source, name + '.png'));
      const size = await file.metadata();
      if (size.width !== 640 || size.height !== 1364) {
        throw new Error('Unexpected screenshot dimensions for ' + name);
      }
      for (const width of [360, 640]) {
        await file.clone().resize(width).webp({ lossless: true, effort: 5 })
          .toFile(path.join(output, name + '-' + width + '.webp'));
      }
    }
  }
}

encode().catch(error => {
  console.error(error.message);
  process.exitCode = 1;
});
