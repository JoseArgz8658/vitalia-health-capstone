import {normalizeRut} from '../profiles/validation';
import {documentDate,documentFields,documentFolio,documentLabel,documentPerson,uniqueField} from './document-fields';

export type ReferralIdentitySuggestions = {
  fullName:string|null;
  identifier:string|null;
  birthDate:string|null;
  email:string|null;
  phone:string|null;
  sex:string|null;
};

const rutLabels=['RUT','RUN','R.U.T.','RUT paciente','RUT del paciente','RUN paciente','Documento de identidad'];
const emailLabels=['Correo','Correo electrónico','Correo del paciente','Correo electrónico del paciente','Email','E-mail','Email paciente'];
const birthLabels=['Fecha de nacimiento','Nacimiento','F. nac.','Fecha nacimiento','F. nacimiento','Fec. nac.'];
const personPart=(value:string)=>/^[\p{L}\p{M}.'’\- ]+$/u.test(value)?value:null;
const emailValue=(value:string)=>/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(value)?value.toLowerCase():null;
const phoneValue=(value:string)=>/^\+?[0-9][0-9 ()-]*$/.test(value)&&
  /^\d{7,15}$/.test(value.replace(/\D/g,''))?value:null;

function documentRut(values:string[]){
  const parsed=values.map(normalizeRut);
  return parsed[0]&&parsed.every(rut=>rut===parsed[0])?values[0]:null;
}

export function readReferral(text:string,catalog:{code:string;name:string}[]){
  const get=documentFields(text);
  const rutValues=get(rutLabels,32),emailValues=get(emailLabels,100),birthValues=get(birthLabels,25);
  const names=uniqueField(get(['Nombre','Nombres','Nombres del paciente'],90),personPart);
  const surnames=uniqueField(get(['Apellido','Apellidos','Apellidos del paciente'],90),personPart);
  const fullNames=get(['Nombre completo','Nombre del paciente','Nombre paciente','Paciente','Paciente nombre'],100);
  const fullName=uniqueField(fullNames.length?fullNames:[
    ...(names&&surnames?[names+' '+surnames]:names?[names]:[]),
  ],documentPerson);
  const patient:ReferralIdentitySuggestions={
    fullName,identifier:documentRut(rutValues),
    birthDate:uniqueField(birthValues,documentDate),
    email:uniqueField(emailValues,emailValue),
    phone:uniqueField(get(['Teléfono','Teléfono del paciente','Tel paciente','Tel','Celular','Móvil'],35),phoneValue),
    sex:uniqueField(get(['Sexo','Sexo del paciente'],20),v=>{
      const value=v.toLowerCase();
      return ['f','m','femenino','masculino','mujer','hombre'].includes(value)?value:null;
    }),
  };
  const examSections=get(['Examen','Exámenes','Exámenes solicitados','Prestaciones','Prestaciones solicitadas','Pruebas solicitadas'],500);
  // Aceptar filas de catálogo solas o dentro de una sección de prestaciones. No
  // buscar palabras en el motivo, observaciones o historia de la persona.
  const examRows=text.split(/\r?\n|[|│]/).map(row=>documentLabel(row.replace(/^\s*[-•*]\s*/,'').trim()));
  const aliases:Record<string,string[]>={
    glicemia:['Glicemia','Glucemia','Glucosa','Glucosa basal','Glucosa en ayunas'],
    hba1c:['HbA1c','Hb A1c','Hemoglobina glicosilada','Hemoglobina glucosilada'],
  };
  const selected=catalog.filter(item=>[item.name,...(aliases[item.code]??[])].some(alias=>{
    const normalized=documentLabel(alias);
    return normalized&&(examRows.includes(normalized)||
      examSections.some(section=>(' '+documentLabel(section)+' ').includes(' '+normalized+' ')));
  }));
  return {
    suggestedPatient:patient,
    suggestedOtherIdentifier:uniqueField(get(['Pasaporte','Número de pasaporte','N° pasaporte','Identificador externo'],32),
      v=>/^[a-z0-9][a-z0-9/-]{3,31}$/i.test(v)?v:null),
    identityNeedsReview:!!((rutValues.length&&!patient.identifier)||(emailValues.length&&!patient.email)||
      (birthValues.length&&!patient.birthDate)||(fullNames.length&&!fullName)),
    suggestedExams:selected.map(({code,name})=>({code,name})),
    suggestedDocumentReference:uniqueField(get(['Folio','Folio documental','Folio solicitud','Folio de solicitud','Nº solicitud','N° solicitud','Nro solicitud','Número de solicitud','Número de la solicitud','Referencia','Referencia de solicitud','Referencia de la solicitud'],100),documentFolio),
    suggestedPrescriberName:uniqueField(get(['Profesional solicitante','Médico solicitante','Médica solicitante','Derivado por','Solicitado por','Profesional tratante'],120),documentPerson),
    suggestedRequestDate:uniqueField(get(['Fecha de solicitud','Fecha de la solicitud','Fecha solicitud','Fecha de derivación','Fecha de la derivación','Fecha de emisión','Fecha emisión','Emitido el'],25),v=>documentDate(v,'2000-01-01')),
    suggestedOrigin:uniqueField(get(['Institución de origen','Centro de origen','Establecimiento','Establecimiento de origen','Procedencia','Centro derivador'],150)),
    suggestedReason:uniqueField(get(['Motivo','Motivo de derivación','Motivo de la derivación','Motivo de solicitud'],500)),
    suggestedObservations:uniqueField(get(['Observación','Observaciones','Observaciones de la solicitud','Observaciones médicas'],500)),
  };
}

export function suggestReferralIdentity(text:string){
  return readReferral(text,[]).suggestedPatient;
}
