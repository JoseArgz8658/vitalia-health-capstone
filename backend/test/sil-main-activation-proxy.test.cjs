const express = require('express');
const request = require('supertest');
const {createSilMainRouter} = require('../dist/sil/main-router');

test('once operadores se activan desde un mismo proxy sin compartir su cuota', async () => {
  const main = {activateOperator: jest.fn().mockResolvedValue({status:'activated'})};
  const app = express();
  app.use(express.json());
  app.use('/api/sil/main', createSilMainRouter({find: jest.fn()}, main));

  for (let i = 0; i < 11; i++) {
    const response = await request(app).post('/api/sil/main/operators/activate').send({
      email: 'operador' + i + '@example.invalid',
      code: 'a'.repeat(43), password: 'clave-ficticia-de-12',
    });
    expect(response.status).toBe(201);
  }
  expect(main.activateOperator).toHaveBeenCalledTimes(11);
});

test('once pacientes invitados se activan desde el mismo proxy', async () => {
  const main = {activatePatient: jest.fn().mockResolvedValue({activated:true})};
  const app = express();
  app.use(express.json());
  app.use('/api/sil/main', createSilMainRouter({find: jest.fn()}, main));

  for (let i = 0; i < 11; i++) {
    const response = await request(app).post('/api/sil/main/patients/activate').send({
      email: 'paciente' + i + '@example.invalid',
      code: 'b'.repeat(43), password: 'clave-ficticia-de-12',
    });
    expect(response.status).toBe(201);
  }
  expect(main.activatePatient).toHaveBeenCalledTimes(11);
});
