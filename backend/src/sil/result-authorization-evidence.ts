import {randomUUID,createHash} from 'node:crypto';
import {approvedResultDigest,type ReportValue} from './main-generated-report';
import {readResultsMetadata,suggestMainResults} from './main-results-preview';

type Value=Pick<ReportValue,'examCode'|'analyte'|'unit'|'numericValue'>;
type Metadata=ReturnType<typeof readResultsMetadata>;
type Scope={labId:string;orderId:string;operatorId:string};
export type AuthorizationEvidence={
  authorizedBy:string;authorizationReference:string;authorizationDate:string;
  documentSha:string;resultSha:string;source:'pdf';
};
export function createAuthorizationEvidenceCache(now=Date.now){
  const entries=new Map<string,{scope:Scope;expires:number;evidence:AuthorizationEvidence}>();
  const same=(a:Scope,b:Scope)=>a.labId===b.labId&&a.orderId===b.orderId&&a.operatorId===b.operatorId;
  return {
    // Only an unambiguous digital document with every required value, unit
    // and exact sample barcode match is eligible for reusable authorization.
    issue(scope:Scope,preview:ReturnType<typeof suggestMainResults>,bytes:Buffer){
      for(const [key,entry] of entries)if(entry.expires<=now()||same(entry.scope,scope))entries.delete(key);
      if(preview.state!=='text_ready'||!preview.metadata||!preview.items.length||
        preview.items.some(item=>item.suggestedValue===null))return null;
      const {authorizedBy,authorizationReference,authorizationDate}=preview.metadata as Metadata;
      if(!authorizedBy||authorizedBy.length<3||!authorizationReference||authorizationReference.length<6||
        !authorizationDate||!/^\d{4}-\d{2}-\d{2}$/.test(authorizationDate)||
        !Number.isFinite(Date.parse(authorizationDate))||Date.parse(authorizationDate)>now())return null;
      const values=preview.items.map(item=>({examCode:item.examCode,analyte:item.analyte,
        unit:item.unit,numericValue:item.suggestedValue!}));
      const evidence:AuthorizationEvidence={authorizedBy,authorizationReference,authorizationDate,
        documentSha:createHash('sha256').update(bytes).digest('hex'),
        resultSha:approvedResultDigest(values),source:'pdf'};
      if(entries.size>=32)entries.delete(entries.keys().next().value!);
      const token=randomUUID();
      entries.set(token,{scope,expires:now()+15*60*1000,evidence});
      return token;
    },
    consume(scope:Scope,token:string|undefined,values:Value[]){
      if(!token)return null;
      const entry=entries.get(token);
      if(!entry||!same(entry.scope,scope))return null;
      entries.delete(token);
      if(entry.expires<=now()||approvedResultDigest(values)!==entry.evidence.resultSha)return null;
      return entry.evidence;
    },
    discard(scope:Scope){
      for(const [key,entry] of entries)if(same(entry.scope,scope))entries.delete(key);
    },
  };
}
export function matchingAuthorizationEvidence(value:unknown,values:Value[]):AuthorizationEvidence|null{
  if(!value||typeof value!=='object'||!values.length)return null;
  const e=value as Partial<AuthorizationEvidence>;
  if(e.source!=='pdf'||typeof e.documentSha!=='string'||! /^[a-f0-9]{64}$/.test(e.documentSha)||
    e.resultSha!==approvedResultDigest(values)||
    typeof e.authorizedBy!=='string'||e.authorizedBy.length<3||e.authorizedBy.length>150||
    typeof e.authorizationReference!=='string'||e.authorizationReference.length<6||e.authorizationReference.length>150||
    typeof e.authorizationDate!=='string'||!/^\d{4}-\d{2}-\d{2}$/.test(e.authorizationDate)||
    !Number.isFinite(Date.parse(e.authorizationDate))||Date.parse(e.authorizationDate)>Date.now())return null;
  return e as AuthorizationEvidence;
}
