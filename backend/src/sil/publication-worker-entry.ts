import {rm,writeFile} from 'node:fs/promises';
import {readDatabaseConfig} from '../database/config';
import {createDatabasePool} from '../database/pool';
import {checkDatabaseAvailability} from '../database/availability';
import {evaluationDatabase,isEvaluationInstance} from '../database/evaluation-047-native';
import {evaluationWorker048,verifyEvaluation048Role} from '../database/evaluation-048-access';
import {verifyEvaluation048History} from '../database/evaluation-048-upgrade';
import {createPublicationNoticeProcessor,verifyPublicationNoticeSchema} from './publication-worker';

const readyFile='/tmp/vitalia-publication-ready';
async function main(){
  await rm(readyFile,{force:true});
  const config=readDatabaseConfig(process.env);
  const instance=process.env.VITALIA_047_INSTANCE;
  if(process.env.VITALIA_RUNTIME!=='container'||process.env.VITALIA_EVALUATION_047!=='YES'||
    process.env.VITALIA_SIL_PUBLICATION_OUTBOX!=='YES'||config.host!=='postgres'||config.port!==5432||
    config.database!==evaluationDatabase||config.user!==evaluationWorker048||!isEvaluationInstance(instance))
    throw new Error('Identidad de procesador inválida.');
  const db=createDatabasePool(config);
  let stop:(()=>Promise<void>)|undefined;
  let keepAlive:ReturnType<typeof setInterval>|undefined;
  let closing:Promise<void>|undefined;
  function shutdown(){
    if(!closing)closing=(async()=>{
      if(keepAlive)clearInterval(keepAlive);
      try{await rm(readyFile,{force:true});await stop?.();}
      finally{await db.end();}
    })();
    return closing;
  }
  try{
    await checkDatabaseAvailability(db);
    await verifyEvaluation048Role(db,evaluationWorker048);
    await verifyPublicationNoticeSchema(db);
    const tx=await db.connect();
    try{
      await tx.query('BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY');
      await verifyEvaluation048History(tx,instance);
      await tx.query('COMMIT');
    }catch(error){await tx.query('ROLLBACK');throw error;}
    finally{tx.release();}
    stop=createPublicationNoticeProcessor(db).start();
    // El temporizador interno del procesador no mantiene vivo el proceso.
    keepAlive=setInterval(()=>{},60000);
    await writeFile(readyFile,'ready\n',{mode:0o600});
    const terminate=()=>{void shutdown().catch(()=>{process.exitCode=1;});};
    process.once('SIGTERM',terminate);
    process.once('SIGINT',terminate);
    console.info('Procesador de avisos 048 iniciado.');
  }catch(error){await shutdown();throw error;}
}
void main().catch(()=>{
  console.error('No se pudo iniciar el procesador de avisos 048.');
  process.exitCode=1;
});
