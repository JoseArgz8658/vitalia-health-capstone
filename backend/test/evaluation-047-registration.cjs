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
  await page.locator('input:focus').fill(value);
}

async function openRegistration(page, button, email, password) {
  await page.goto(tlsRoot, {waitUntil:'domcontentloaded'});
  await button('Crear cuenta de paciente').click();
  for (const [field, value] of [
    ['email', email], ['password', password], ['confirmation', password],
  ]) {
    await typeIn(page, page.locator(`[flt-semantics-identifier="patient-registration-${field}"]`), value);
  }
}

async function submit(page, path, action) {
  const [response] = await Promise.all([
    page.waitForResponse(response => new URL(response.url()).pathname === path &&
      response.request().method() === 'POST', {timeout:15000}),
    action(),
  ]);
  assert.equal(response.url(), tlsRoot + path, 'La API debe usar el origen HTTPS de la aplicación');
  return response;
}

async function registerInEdge(browser, email) {
  const password = randomUUID();
  const otherPassword = randomUUID();
  const context = await browser.newContext({
    ignoreHTTPSErrors:true, // Certificado autofirmado del runner descartable.
    viewport:{width:1440, height:1050},
  });
  const page = await context.newPage();
  const button = name => page.getByRole('button', {name, exact:true});
  const foreignApi = new Set();
  const failedApi = new Set();
  page.on('request', request => {
    const url = new URL(request.url());
    if (url.pathname.startsWith('/api/') && url.origin !== tlsRoot) foreignApi.add(url.origin);
  });
  page.on('requestfailed', request => {
    if (new URL(request.url()).pathname.startsWith('/api/')) {
      failedApi.add(request.failure()?.errorText ?? 'error de conexión');
    }
  });
  let stage = 'abrir y completar el formulario';
  try {
    await openRegistration(page, button, email.replace('@example.invalid', '@example.com'), password);
    stage = 'validar el dominio ficticio antes de enviar';
    await button('Crear cuenta').click();
    await page.getByText('Usa un correo ficticio @example.invalid.', {exact:true}).waitFor();
    await typeIn(page, page.locator('[flt-semantics-identifier="patient-registration-email"]'), email);

    stage = 'registrar por HTTPS y recibir respuesta';
    const accepted = await submit(page, registrationPath, () => button('Crear cuenta').click());
    assert.equal(accepted.status(), 202);
    const receipt = await accepted.json();
    await button('Volver a iniciar sesión').waitFor();

    stage = 'comprobar registro duplicado';
    await openRegistration(page, button, email, otherPassword);
    const duplicate = await submit(page, registrationPath, () => button('Crear cuenta').click());
    assert.equal(duplicate.status(), 202);
    assert.deepEqual(await duplicate.json(), receipt, 'La respuesta no revela si la cuenta existía');

    stage = 'volver al acceso e ingresar con las credenciales originales';
    await button('Volver a iniciar sesión').click();
    const emailField = page.getByRole('textbox').first();
    await emailField.waitFor();
    const bounds = await emailField.boundingBox();
    assert.ok(bounds);
    await page.mouse.click(bounds.x + bounds.width / 2, bounds.y + bounds.height / 2);
    assert.equal(await page.locator('input:focus').inputValue(), email);
    await page.keyboard.press('Tab');
    await page.locator('input[type="password"]:focus').fill(password);
    const login = await submit(page, loginPath, () => button('Iniciar sesión').click());
    assert.equal(login.status(), 200);
    const session = await login.json();
    assert.equal(session.user.email, email);
    assert.equal(session.user.role, 'paciente');
    await button('Mis informes').first().waitFor();

    stage = 'comprobar que el registro duplicado no cambió la contraseña';
    const wrongPassword = await context.request.post(tlsRoot + loginPath, {
      data:{email, password:otherPassword, mode:'paciente'},
    });
    assert.equal(wrongPassword.status(), 401);
    assert.deepEqual([...foreignApi], [], 'La API no debe apuntar a localhost del cliente ni a otro origen');
    assert.deepEqual([...failedApi], [], 'No deben fallar conexiones a la API');
    console.log('Edge y Nginx HTTPS: formulario, cuenta nueva, duplicado e inicio de sesión verificados.');
    return session;
  } catch (error) {
    // Los errores originales de Playwright pueden contener lo escrito en los campos.
    throw new Error(`Registro en Edge: ${stage} (${error.name}). Errores de conexión: ${[...failedApi].join(', ') || 'ninguno'}.`);
  } finally {
    await context.close();
  }
}

module.exports = {registerInEdge};
