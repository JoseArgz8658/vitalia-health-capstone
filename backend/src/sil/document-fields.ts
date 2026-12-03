/** Lectura de campos rotulados. Preserva los valores tal como aparecen en el PDF. */
const compact=(text:string)=>text.replace(/\s+/g,' ').trim();
export const documentLabel=(value:string)=>value.normalize('NFD')
  .replace(/\p{M}/gu,'').toLowerCase().replace(/[^\p{L}\d%]+/gu,' ').trim();

export function documentFields(text:string){
  const fields=new Map<string,string[]>();
  for(const line of text.split(/\r?\n/)){
    const cells=line.split(/\s*[|│]\s*|(?:\t+| {2,})(?=[\p{L}][\p{L} .°º/()-]{0,60}:)/u);
    for(let index=0;index<cells.length;index++){
      const cell=cells[index];
      const pair=/^\s*([\p{L}\p{N} .°º/()-]{2,65})\s*:\s*(\S.*)$/u.exec(cell)
        ?? /^\s*([\p{L}][\p{L} .°º/()-]{1,64}?)(?:\t+| {2,})(\S.*)$/u.exec(cell);
      const labelOnly=/^\s*([\p{L}\p{N} .°º/()-]{2,65})\s*:?\s*$/u.exec(cell);
      const next=cells[index+1];
      const parts=pair??(labelOnly&&next?.trim()&&!next.includes(':')
        ?[cell,labelOnly[1],next]:null);
      if(parts&&!pair)index++;
      if(!parts)continue;
      const label=documentLabel(parts[1]);
      const values=fields.get(label)??[];
      values.push(compact(parts[2]).replace(/[\p{Cc}\p{Cf}]/gu,''));
      fields.set(label,values);
    }
  }
  return (labels:string[],max=120)=>labels.flatMap(label=>fields.get(documentLabel(label))??[])
    .map(value=>value.length<=max?value:'');
}

export function uniqueField(values:string[],parse:(v:string)=>string|null=v=>v||null){
  const normalized=values.map(value=>parse(value));
  const first=normalized[0];
  return first&&normalized.every(value=>value===first)?first:null;
}

export function documentDate(value:string,minimum='1900-01-01'):string|null{
  const iso=/^\d{4}-\d{2}-\d{2}$/.test(value)?value:null;
  const local=/^(\d{1,2})([./-])(\d{1,2})\2(\d{4})$/.exec(value);
  const date=iso??(local?`${local[4]}-${local[3].padStart(2,'0')}-${local[1].padStart(2,'0')}`:null);
  if(!date)return null;
  const parsed=new Date(date+'T00:00:00Z');
  return Number.isFinite(parsed.getTime())&&parsed.toISOString().slice(0,10)===date&&
    date>=minimum&&date<=new Date().toISOString().slice(0,10)?date:null;
}

export const documentPerson=(value:string)=>/^[\p{L}\p{M}.'’\-]+(?: [\p{L}\p{M}.'’\-]+)+$/u.test(value)?value:null;
export const documentFolio=(value:string)=>/^(?=[a-z0-9._/-]*\d)[a-z0-9][a-z0-9._/-]{2,98}$/i.test(value)?value:null;
