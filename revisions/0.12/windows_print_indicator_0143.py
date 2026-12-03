"""Read existing printer name and update timestamp for the Windows indicator only."""
from pathlib import Path
p=Path('web/src-tauri/src/queue.rs')
s=p.read_text(encoding='utf-8')
def change(old,new):
 global s
 assert s.count(old)==1, f'Unexpected queue diagnostic anchor: {old}'
 s=s.replace(old,new,1)
change('pub struct JobState {pub id:String,pub store_id:String,pub state:String,pub error:Option<String>,pub attempts:i64,pub spool_id:Option<i64>}',
 'pub struct JobState {pub id:String,pub store_id:String,pub state:String,pub error:Option<String>,pub attempts:i64,pub spool_id:Option<i64>,pub printer:String,pub updated_at:i64}')
change('SELECT id,store_id,state,error,attempts,spool_id FROM jobs WHERE store_id=?',
 'SELECT id,store_id,state,error,attempts,spool_id,printer,updated_at FROM jobs WHERE store_id=?')
change('attempts:r.get(4)?,spool_id:r.get(5)?}', 'attempts:r.get(4)?,spool_id:r.get(5)?,printer:r.get(6)?,updated_at:r.get(7)?}')
s+=r'''
#[cfg(test)] mod printer_indicator_tests {
 use super::*;
 #[test] fn queue_health_reads_existing_metadata_without_mutating_jobs(){
  let mut db=open(Path::new(":memory:")).unwrap();
  let j=Job{id:uuid::Uuid::new_v4().to_string(),store_id:uuid::Uuid::new_v4().to_string(),printer:"Thermal".into(),width:58,receipt:"Test".into()};
  enqueue(&db,&j).unwrap();
  claim(&mut db,&j.store_id).unwrap().unwrap();
  finish(&db,&j.id,"error",Some("offline"),None).unwrap();
  let first=list(&db,&j.store_id).unwrap();
  assert_eq!(first[0].printer,"Thermal");
  assert!(first[0].updated_at>0);
  assert_eq!(first[0].state,"error");
  let second=list(&db,&j.store_id).unwrap();
  assert_eq!(second[0].updated_at,first[0].updated_at);
  assert_eq!(second[0].attempts,first[0].attempts);
  assert_eq!(second[0].error,first[0].error);
 }
}
'''
p.write_text(s,encoding='utf-8')
