'use strict';

const assert = require('node:assert/strict');
const {randomUUID} = require('node:crypto');

const registrationPath = '/api/auth/register';
const loginPath = '/api/auth/login';
const tlsRoot = 'https://vitalia-evaluacion.test:5443';

async function typeIn(page, field, value) {
  await field.scrollIntoViewIfNeeded();
  const bounds = await field.boundingBox();
  assert.ok(bounds, 'Campo visible');
  await page.mouse.click(bounds.x + bounds.width / 2, bounds.y + bounds.height / 2);
  await typeInFocusedEditor(page.locator('input:focus'), value);
}

async function typeInFocusedEditor(input, value) {
  await input.waitFor();
  // Flutter Web puede reconstruir el editor al enfocar otro campo.
  await input.evaluate(() => new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done))));
  await input.press('Control+a');
  await input.pressSequentially(value, {delay:15});
  assert.ok(await input.inputValue() === value, 'El editor debe conservar el valor completo');
}

async function openRegistration(page, button, root, email, password) {
  await page.goto(root, {waitUntil:'domcontentloaded'});
  await button('Crear cuenta de paciente').click();
  for (const [field, value] of [
    ['email', email], ['password', password], ['confirmation', password],
  ]) {
    await typeIn(page, page.locator(`[flt-semantics-identifier="patient-registration-${field}"]`), value);
  }
}

async function submit(page, root, path, action) {
  const [response] = await Promise.all([
    page.waitForResponse(response => new URL(response.url()).pathname === path &&
      response.request().method() === 'POST', {timeout:15000}),
    action(),
  ]);
  assert.equal(response.url(), root + path, 'La API debe usar el mismo origen de la aplicación');
  return response;
}

async function registerInEdge(browser, email, root = tlsRoot) {
  const password = randomUUID();
  const otherPassword = randomUUID();
  const context = await browser.newContext({
    ignoreHTTPSErrors:root === tlsRoot, // Certificado autofirmado del runner descartable.
    viewport:{width:1440, height:1050},
  });
  const page = await context.newPage();
  const button = name => page.getByRole('button', {name, exact:true});
  const foreignApi = new Set();
  const failedApi = new Set();
  page.on('request', request => {
    const url = new URL(request.url());
    if (url.pathname.startsWith('/api/') && url.origin !== root) foreignApi.add(url.origin);
  });
  page.on('requestfailed', request => {
    if (new URL(request.url()).pathname.startsWith('/api/')) {
      failedApi.add(request.failure()?.errorText ?? 'error de conexión');
    }
  });
  let stage = 'abrir y completar el formulario';
  try {
    await openRegistration(page, button, root, email.replace('@example.invalid', '@example.com'), password);
    stage = 'validar el dominio ficticio antes de enviar';
    await button('Crear cuenta').click();
    // Flutter Web conserva el mensaje de validación en el árbol semántico
    // aunque el navegador no lo marque como visible durante el reflujo del formulario.
    const validation = page.getByText('Usa un correo ficticio @example.invalid.', {exact:true});
    // Flutter puede exponer el mismo aviso como texto visual y semántico.
    // Seleccionar la primera coincidencia evita una infracción de modo estricto
    // de Playwright cuando ambas representaciones están adjuntas.
    await validation.first().waitFor({state:'attached'});
    assert.ok(await validation.count() > 0, 'El dominio de evaluación debe rechazarse antes del envío');

    stage = 'completar el formulario con un correo ficticio';
    await openRegistration(page, button, root, email, password);
    stage = 'registrar y recibir respuesta';
    const accepted = await submit(page, root, registrationPath, () => page.keyboard.press('Enter'));
    assert.equal(accepted.status(), 202);
    const receipt = await accepted.json();
    await button('Volver a iniciar sesión').waitFor();

    stage = 'comprobar registro duplicado';
    await openRegistration(page, button, root, email, otherPassword);
    const duplicate = await submit(page, root, registrationPath, () => page.keyboard.press('Enter'));
    assert.equal(duplicate.status(), 202);
    assert.deepEqual(await duplicate.json(), receipt, 'La respuesta no revela si la cuenta existía');

    stage = 'volver al formulario de acceso del paciente';
    await button('Volver a iniciar sesión').click();
    await button('Crear cuenta de paciente').waitFor();
    stage = 'completar el acceso con las mismas credenciales';
    await typeIn(page, page.getByRole('textbox').first(), email);
    await page.keyboard.press('Tab');
    await typeInFocusedEditor(page.locator('input[type="password"]:focus'), password);
    stage = 'enviar el inicio de sesión';
    const login = await submit(page, root, loginPath, () => page.keyboard.press('Enter'));
    const sent = login.request().postDataJSON();
    assert.ok(sent.email === email && sent.password === password && sent.mode === 'paciente',
      'El acceso debe usar las credenciales originales y el modo paciente');
    stage = 'comprobar respuesta de inicio de sesión HTTP ' + login.status();
    assert.equal(login.status(), 200);
    const session = await login.json();
    assert.equal(session.user.email, email);
    assert.equal(session.user.role, 'paciente');
    await button('Mis informes').first().waitFor();

    stage = 'comprobar que el registro duplicado no cambió la contraseña';
    const wrongPasswordStatus = await page.evaluate(async ({path, credentials}) => {
      const response = await fetch(path, {
        method:'POST',
        headers:{'Content-Type':'application/json'},
        body:JSON.stringify(credentials),
      });
      return response.status;
    }, {path:loginPath, credentials:{email, password:otherPassword, mode:'paciente'}});
    assert.equal(wrongPasswordStatus, 401);
    assert.deepEqual([...foreignApi], [], 'La API no debe apuntar a localhost del cliente ni a otro origen');
    assert.deepEqual([...failedApi], [], 'No deben fallar conexiones a la API');
    console.log('Edge: formulario, cuenta nueva, duplicado e inicio de sesión verificados en ' + root + '.');
    return session;
  } catch (error) {
    // Los errores originales de Playwright pueden contener lo escrito en los campos.
    const displayed = [];
    for (const message of [
      'Escribe un correo válido.', 'Usa un correo ficticio @example.invalid.',
      'Usa al menos 12 caracteres.', 'Las contraseñas no coinciden.',
      'No se pudo conectar con el servidor.', 'El servidor tardó demasiado en responder.',
    ]) {
      if (await page.getByText(message,{exact:true}).count()) displayed.push(message);
    }
    throw new Error(`Registro en Edge: ${stage} (${error.name}). Formulario: ${displayed.join(' ') || 'sin avisos'}. Errores de conexión: ${[...failedApi].join(', ') || 'ninguno'}.`);
  } finally {
    await context.close();
  }
}

module.exports = {registerInEdge};
