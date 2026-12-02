import { randomUUID } from 'node:crypto';
import { spawn } from 'node:child_process';
import { access, open } from 'node:fs/promises';
import { isAbsolute, join, resolve } from 'node:path';
import { runEvaluation } from './evaluation-047';
import { evaluationDatabase, evaluationSecrets, nativeRuntime, nativeApp, nativeOwner,
  provisionNative } from './evaluation-047-native';

interface Input {
  port: number;
  webPort: number;
  key: string;
  state: string;
  admin?: { user: string; password: string };
  replaceConfirmation?: string;
}

async function main(command: string, input: Input) {
  const { key, port, webPort, state } = input;
  if (![port, webPort].every(value => Number.isInteger(value) && value > 0 && value <= 65535) ||
      port === webPort || !isAbsolute(state)) {
    throw new Error('Configuración local inválida.');
  }
  const { instance, derive } = evaluationSecrets(key);
  const runtime = {
    VITALIA_RUNTIME: nativeRuntime, VITALIA_SIL_MAIN_MODE: 'YES', VITALIA_047_INSTANCE: instance,
    PGHOST: '127.0.0.1', PGPORT: String(port), PGDATABASE: evaluationDatabase,
  };
  if (command === '--start') {
    const web = join(state, 'runtime', 'web');
    await access(join(web, 'index.html'));
    await access(join(web, 'main.dart.js'));
    const env = Object.fromEntries(Object.entries(process.env).filter(([name]) =>
      !/^(PG|VITALIA_|NODE_OPTIONS$|NODE_PATH$|HOST$|PORT$)/i.test(name)));
    const marker = 'vitalia-native047-' + randomUUID();
    const server = resolve(__dirname, '../server.js');
    const log = await open(join(state, 'backend.log'), 'a');
    try {
      const child = spawn(process.execPath, [server, marker], {
        cwd: state, detached: true, windowsHide: true, stdio: ['ignore', log.fd, log.fd],
        env: { ...env, ...runtime, PGUSER: nativeApp, PGPASSWORD: derive('native-app'),
          VITALIA_EVALUATION_047: 'YES', VITALIA_047_NATIVE_WEB: web,
          HOST: '127.0.0.1', PORT: String(webPort) },
      });
      await new Promise<void>((done, fail) => {
        child.once('spawn', done);
        child.once('error', fail);
      });
      child.unref();
      return { pid: child.pid, marker, executable: process.execPath };
    } finally {
      await log.close();
    }
  }
  if (command === '--prepare') {
    if (!input.admin) throw new Error('Faltan las credenciales del administrador autorizado de PostgreSQL.');
    await provisionNative({ port, key, ...input.admin });
  }
  return runEvaluation(command, {
    ...runtime, PGUSER: nativeOwner, PGPASSWORD: derive('native-owner'), VITALIA_047_KEY: key,
    VITALIA_047_RESET_PROOF:command==='--replace-scenario' &&
      input.replaceConfirmation==='REEMPLAZAR SOLO 047'
      ? 'REEMPLAZAR_047_'+instance : undefined,
  });
}

async function fromStdin() {
  let encoded = '';
  for await (const chunk of process.stdin) {
    encoded += String(chunk);
    if (encoded.length > 64_000) throw new Error('Configuración local demasiado extensa.');
  }
  const input = JSON.parse(Buffer.from(encoded.trim(), 'base64').toString('utf8')) as Input;
  return main(process.argv[2], input);
}

void fromStdin().then(result => process.stdout.write(JSON.stringify(result) + '\n')).catch(error => {
  // Los errores SQL/Node pueden contener parámetros de conexión. Mostrar solo diagnósticos propios.
  const safeMessage = error instanceof Error && error.constructor === Error ? error.message : null;
  const internal = error && (typeof error.code === 'string' || typeof error.severity === 'string');
  console.error(!internal && safeMessage ? safeMessage : 'Falló la operación nativa. Revisa PostgreSQL, la compilación y los permisos locales.');
  process.exitCode = 1;
});
