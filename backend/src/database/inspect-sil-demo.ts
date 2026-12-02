import type { PoolClient } from 'pg';

const quote = (name: string) => '"'+name.replace(/"/g,'""')+'"';
const list = (size: number, value: (index: number) => string) =>
  Array.from({length:size},(_,index)=>value(index+1));

// Each predicate declares the exact keys emitted by this seed. Relations
// added during evaluation are reported as dependencies, even if in the same lab.
export async function inspectSyntheticSeed(
  tx: PoolClient, id: (key: string) => string, email: (role: string,index: number)=>string,
) {
  const labs=[id('lab:0'),id('lab:1')];
  const operatorIndices=[1,2,3,4,8,9,10];
  const operators=operatorIndices.map(i=>id('operator:'+i));
  const patients=list(20,i=>id('patient:'+i));
  const accounts=[...operators,...patients];
  const addresses=[...operatorIndices.map(i=>email('operador',i)),...list(20,i=>email('paciente',i))];
  const orderKeys=list(100,i=>id('order:'+i));
  const published=(i:number)=>i<=54||i%4===0;
  const reports=list(100,i=>published(i)||i%4===1?id('report:'+i):'').filter(Boolean);
  const auditKeys=[
    ...list(2,i=>id('audit:lab:'+(i-1))),
    ...list(4,i=>id('audit:site:'+Math.floor((i-1)/2)+':'+((i-1)%2))),
    ...operatorIndices.map(i=>id('audit:staff:'+i)),
    ...list(100,i=>id('audit:order:'+i)),
    ...list(100,i=>published(i)||i%4===1?id('audit:report:'+i):'').filter(Boolean),
    ...list(100,i=>published(i)?id('audit:published:'+i):'').filter(Boolean),
    ...list(12,i=>id('audit:pending:'+i)),
  ];
  type Rule={sql: (alias:string,offset?:number)=>string; params:string[][]};
  const rules=new Map<string,Rule>();
  const qualify=(table:string)=>'public.'+quote(table);
  function add(table:string,keys:string[],values:string[],extra=''){
    const relation='vitalia_'+table;
    rules.set(relation,{
      sql:(a,n=0)=> `concat_ws('|',${keys.map(k=>a+'.'+quote(k)).join(',')})=ANY($${n+1}::text[])`+
        (extra?' AND '+extra.replace(/@/g,a+'.'):''),
      params:[values],
    });
  }
  add('sil_main_laboratories',['id'],labs);
  add('sil_main_sites',['lab_id','id'],list(4,i=>{
    const lab=Math.floor((i-1)/2);
    return labs[lab]+'|'+id('site:'+lab+':'+((i-1)%2));
  }));
  add('accounts',['id','email','role_code'],accounts.map((account,i)=>
    account+'|'+addresses[i]+'|'+(i<operators.length?'operador_laboratorio':'paciente')));
  // Solo estas dos identidades de ensayo pueden cambiar su correo de acceso.
  // Se siguen verificando UUID y rol; las restantes cuentas no se renombran.
  const seededAccounts=rules.get('vitalia_accounts')!;
  rules.set('vitalia_accounts',{
    sql:(a,n=0)=>`(${seededAccounts.sql(a,n)} OR
      (${a}."id"=ANY($${n+2}::uuid[]) AND ${a}."role_code"='operador_laboratorio')
      OR (${a}."id"=ANY($${n+3}::uuid[]) AND ${a}."role_code"='paciente'))`,
    params:[...seededAccounts.params,[id('operator:3')],[id('patient:1')]],
  });
  add('account_roles',['account_id','role_code'],accounts.map((account,i)=>
    account+'|'+(i<operators.length?'operador_laboratorio':'paciente')),
  "@grant_source='account_created' AND @invitation_id IS NULL");
  add('people',['id','account_id'],list(20,i=>id('person:'+i)+'|'+patients[i-1]));
  add('patient_profiles',['person_id'],list(20,i=>id('person:'+i)));
  add('sil_main_staff',['lab_id','account_id'],operators.map((account,i)=>labs[i<4?0:1]+'|'+account));
  add('sil_main_staff_sites',['lab_id','account_id','site_id'],operators.flatMap((account,i)=>{
    const lab=i<4?0:1;
    const scope=operatorIndices[i]%3;
    return Array.from({length:scope},(_,site)=>labs[lab]+'|'+account+'|'+id('site:'+lab+':'+site));
  }));
  add('sil_main_patients',['lab_id','patient_id','identity_evidence_reference'],patients.map((account,i)=>
    labs[i<12?0:1]+'|'+account+'|IDENTIDAD-FICTICIA-'+(i+1)));
  add('sil_main_orders',['id'],orderKeys);
  add('sil_main_order_exams',['order_id','exam_code'],orderKeys.flatMap((order,i)=>
    (i+1)%3===0?[order+'|glicemia',order+'|hba1c']:[order+'|glicemia']));
  add('sil_main_medical_requests',['id'],list(100,i=>id('request:'+i)));
  add('sil_main_reports',['id'],reports);
  add('sil_main_pending_requests',['id'],list(12,i=>id('pending:'+i)));
  add('sil_main_audit',['id'],auditKeys,`@details = '{"showcase":true,"origin":"synthetic_seed"}'::jsonb`);

  const markers=await tx.query<{total:number}>(`SELECT count(*)::int AS total
    FROM public.vitalia_sil_main_audit
    WHERE (lab_id,id) IN (($1::uuid,$2::uuid),($3::uuid,$4::uuid))
      AND action='laboratory_created'
      AND details = '{"showcase":true,"origin":"synthetic_seed"}'::jsonb`,
  [labs[0],id('audit:lab:0'),labs[1],id('audit:lab:1')]);
  const inventory=[];
  for(const [table,rule] of rules){
    const result=await tx.query<{total:number}>(`SELECT count(*)::int AS total
      FROM ${qualify(table)} t WHERE ${rule.sql('t')}`,rule.params);
    inventory.push({table,expected:rule.params[0].length,matched:result.rows[0].total});
  }
  type ForeignKey={child_schema:string;child_table:string;parent_table:string;child_columns:string[];parent_columns:string[]};
  const keys=await tx.query<ForeignKey>(`SELECT
    ns.nspname AS child_schema, child.relname AS child_table, parent.relname AS parent_table,
    ARRAY(SELECT a.attname::text FROM unnest(f.conkey) WITH ORDINALITY AS k(attnum,n)
      JOIN pg_attribute a ON a.attrelid=f.conrelid AND a.attnum=k.attnum ORDER BY k.n) AS child_columns,
    ARRAY(SELECT a.attname::text FROM unnest(f.confkey) WITH ORDINALITY AS k(attnum,n)
      JOIN pg_attribute a ON a.attrelid=f.confrelid AND a.attnum=k.attnum ORDER BY k.n) AS parent_columns
    FROM pg_constraint f JOIN pg_class child ON child.oid=f.conrelid
    JOIN pg_namespace ns ON ns.oid=child.relnamespace
    JOIN pg_class parent ON parent.oid=f.confrelid
    JOIN pg_namespace ps ON ps.oid=parent.relnamespace
    WHERE f.contype='f' AND ps.nspname='public' AND parent.relname=ANY($1::text[])
    ORDER BY ns.nspname,child.relname,f.oid`,[[...rules.keys()]]);
  const dependencies=[];
  for(const fk of keys.rows){
    const target=rules.get(fk.parent_table)!;
    const candidate=fk.child_schema==='public'?rules.get(fk.child_table):undefined;
    const child=quote(fk.child_schema)+'.'+quote(fk.child_table);
    const join=fk.child_columns.map((col,i)=>`c.${quote(col)}=p.${quote(fk.parent_columns[i])}`).join(' AND ');
    const unmatched=candidate?`AND NOT COALESCE((${candidate.sql('c',target.params.length)}),false)`:'';
    const result=await tx.query<{present:boolean}>(`SELECT EXISTS(
      SELECT 1 FROM ${child} c JOIN ${qualify(fk.parent_table)} p ON ${join}
      WHERE (${target.sql('p')}) ${unmatched}) AS present`,
    [...target.params,...(candidate?.params??[])]);
    if(result.rows[0].present)dependencies.push({relation:fk.child_schema+'.'+fk.child_table,referenced:fk.parent_table});
  }
  // 047 protects audit rows from deletion. A complete retirement in a shared
  // database needs a separate, approved policy even if no foreign records exist.
  return {
    originVerified:markers.rows[0].total===2,
    inventory,
    dependencies,
    auditProtected:true,
    deletionAllowed:false,
  };
}
