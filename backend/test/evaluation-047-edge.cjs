'use strict';

const assert = require('node:assert/strict');
const {readFileSync} = require('node:fs');
const {chromium} = require(process.env.VITALIA_JOURNEY_PLAYWRIGHT);
const root = 'http://127.0.0.1:5173';

async function main(){
  const credentials=JSON.parse(readFileSync(0,'utf8'));
  const cases=[
    [credentials.administrador,'#/administracion','Operadores y permisos'],
    [credentials.operador,'#/laboratorio','Recibir solicitud'],
    [credentials.paciente,'','Mis informes'],
  ];
  const browser=await chromium.launch({channel:'msedge'});
  try{
    for (const [account,route,expected] of cases){
      const page=await browser.newPage({viewport:{width:1440,height:1050}});
      try{
        const foreign=new Set();
        page.on('request',request=>{
          const url=new URL(request.url());
          if (['http:','https:'].includes(url.protocol) && url.origin!==root) foreign.add(url.origin);
        });
        await page.goto(root+'/'+route,{waitUntil:'domcontentloaded'});
        const field=page.getByRole('textbox').first();
        const bounds=await field.boundingBox({timeout:15000});
        assert.ok(bounds,'Correo visible');
        await page.mouse.click(bounds.x+bounds.width/2,bounds.y+bounds.height/2);
        await page.locator('input:focus:not([type="password"])').fill(account.email);
        await page.keyboard.press('Tab');
        await page.locator('input[type="password"]:focus').fill(account.password);
        const [login]=await Promise.all([
          page.waitForResponse(response=>response.url()===root+'/api/auth/login' && response.request().method()==='POST'),
          page.getByRole('button',{name:'Iniciar sesión',exact:true}).click(),
        ]);
        assert.equal(login.status(),200);
        assert.equal((await login.json()).user.role,account.mode);
        await page.getByRole('button',{name:expected,exact:true}).first().waitFor({timeout:15000});
        assert.deepEqual([...foreign],[],'La aplicación solicitó un origen ajeno a localhost.');
        console.log('Edge y Compose 047: panel verificado para '+account.mode+'.');
      } catch (error) {
        // Playwright puede incluir valores de campos en sus mensajes internos.
        throw new Error(account.mode+': falló la verificación del panel ('+error.name+').');
      } finally {
        await page.close();
      }
    }
  } finally {
    await browser.close();
  }
}
main().catch(error=>{console.error(error.message);process.exitCode=1;});
