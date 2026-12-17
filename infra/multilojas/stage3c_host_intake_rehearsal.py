#!/usr/bin/env python3
"""Read-only rehearsal against installed v4 sources; never deploys workers."""
import hashlib, json, pathlib, subprocess, sys, tempfile

HASHES = {
 'platform_financial.py':'4019269317c63f3c085d877477f98729a174c2935797ca9043d03f26512fe439',
 'verify_event.py':'865ccf0bd2e74e4523c0b7ae324177d704c23e67b0463b13d230979cae808000',
 'project_order.py':'5f5f7a2f20237f5b1fcd0a1bcd462b7a34a99fe412bc766c48959accc18a7de7',
 'admission_worker.py':'e202579dc87f653a11773dcddc47a3e99e1b0a72137641c92f4fc0e3610c9df5',
 'verified_admission_retry.py':'a7f4141ca0471529cd1826db7275d25693d2270ab772954104741d326f7aacaf',
 'direct_intake.py':'a03d988ba8329d4d2b124547da0dd9284e22aecc04272fcd06a626939d83cb14',
 'operational_admission.py':'80062b55b4c39d95484fb78716cecc6f4da0178f9b91660b5a7a773f314e3ce8',
 'operational_receipt.py':'5a463f6aafa1ac37c663f3b7cb64fd0e209d9563c1218ea42c571c000301c8c2',
 'direct_financial_evidence.py':'6cb0be8a6d32e7883b5b412548b2ea146c4229ef3aa71688376781f2e06bfb1c',
 'financial_omission.py':'daa479c75647aa36f8d113e276857f0b02df6a0a237977b3e8ad4bf5e45d07b0',
 'pitacco_receipt.py':'62cf32cfeddcda8a82e390baa64191c8d430b62d92172286eaf86ae8c12d3db2',
 'platform_receipt.py':'01b51ea7f181c737c825ff199ff0ffd82051bbb61983f84112d992f5050b6722',
 'customer_contact.py':'fa33d1c32bb1b0a9ce7941ae6ab1b64ad4cd3f86ad91297ab8c548ad8d8093f8',
 'review_recovery_host.py':'fc3e2ebea2b58f4fa2bd2d125ce92b5806141ef95e0269015357c5a15a9df793',
 'inbox.py':'c370272a4b1cfa104da3f64d9bc63e31eb7cfce0b9715ae9a86b74b5d107c054',
 'event_codec.py':'fc98cfc6d5dbd995a2c89da56d4585f9c81c102e286d8d004f1765e3454ea767',
}
OLD=('5764607618813790295','5764608224175853542','8732707e-e0e4-47af-b930-3e7d2d9042b9')
STORE='d4090000-0000-4000-8000-000000000001'
RECOVERY='''    if getattr(db,"operational_admission_enabled",lambda:False)() is True:
        from direct_intake import process_direct_order
        result=process_direct_order(row,reader,db,prepare,enabled=True,now=lambda:now)
        value=result.get("status")
        return value,value in ("admitted","duplicate")
'''

def replace(s,a,b):
    if s.count(a)!=1: raise RuntimeError('anchor_changed')
    return s.replace(a,b)

CHILD=r'''
import sys, pathlib, json, hashlib, copy, time, os
sys.path.insert(0,sys.argv[1])
def block(event,args):
    if event.startswith(('socket.','subprocess.')) or event in ('os.system','os.posix_spawn','os.exec'):
        raise RuntimeError('external_io_blocked')
sys.addaudithook(block)
from verify_event import APP_ID,SHOP_ID,APP_SHOP_ID,verify,InvalidEvent,exact_id
from project_order import request_id,project
from direct_intake import process_direct_order
from admission_worker import process_new_order
from review_recovery_host import recover_one
from event_codec import EventCodec
from inbox import Inbox
store, foreign_shop, foreign_secret, n = sys.argv[2:]
secret=('synthetic-key-'+n+'-only').encode()
now=int(time.time()); oid='9000000000000030001'
data={'order_id':oid,'order_index':11,'status':100,'country':'BR','delivery_type':2,'fulfillment_mode':0,
 'shop':{'shop_id':SHOP_ID,'app_shop_id':APP_SHOP_ID},'order_items':[{'name':'Fixture','amount':1,'sku_price':2500,'total_price':2500}],
 'receive_address':{'formatted_address':'Fixture','first_name':'Fixture','poi_lat':-22.75,'poi_lng':-43.43,'coordinate_type':'wgs84'},
 'pay_method':2,'pay_channel':153,'promotions':[],
 'price':{'order_price':2500,'items_discount':0,'delivery_discount':0,'delivery_price':300,'real_price':2800,'real_pay_price':2800,'refund_price':0,'customer_need_paying_money':2800,'others_fees':{'service_price':0,'coupon_discount':0}}}
def event(d, appshop=APP_SHOP_ID):
    raw=json.dumps({'app_id':APP_ID,'app_shop_id':appshop,'type':'orderNew','timestamp':now,'data':d},separators=(',',':')).encode()
    return raw,hashlib.md5(raw+secret).hexdigest()
raw,sign=event(data)
meta=verify(raw,sign,secret)
for bad, sig, key in [(raw,sign,foreign_secret.encode()),(*event(data,foreign_shop),secret)]:
    try: verify(bad,sig,key)
    except InvalidEvent: pass
    else: raise AssertionError('cross_account_accepted')
queue=pathlib.Path(sys.argv[1])/'queue'; queue.mkdir(mode=0o700)
inbox=Inbox(queue,codec=EventCodec(bytes([int(n)])*32))
assert inbox.record(raw,sign,secret)['recorded'] is True
assert inbox.record(raw,sign,secret)['recorded'] is True
row=inbox.pending_order(); assert row['payload']==raw
assert raw not in inbox.path.read_bytes()
class Reader:
    def __init__(self,d):self.d=d
    def detail(self,x):assert x==oid;return {'errno':0,'data':copy.deepcopy(self.d)}
class DB:
    def __init__(self,uncertain=False):self.writes=[];self.uncertain=uncertain
    def admission_enabled(self):return True
    def operational_admission_enabled(self):return True
    def admitted(self,oid_,req):return False
    def admit(self,s,req,digest,ts,r):
        assert s==store and req==request_id(oid) and r['provider_app_shop_id']==APP_SHOP_ID
        self.writes.append(('normal',r))
        if self.uncertain:raise RuntimeError('write_unknown')
        return {'status':'admitted'}
    def admit_operational(self,s,req,digest,ts,r):
        assert s==store and req==request_id(oid) and r['provider_app_shop_id']==APP_SHOP_ID
        assert r['provider_finance_state']=='unreconciled' and r['provider_payment_review'] is True
        assert r['amount_to_collect'] is None and r['payment_status']=='unknown'
        # The scoped SQL contract rejects these top-level accounting fields.
        # Adapt only at the simulated transport boundary, not in projection.
        omit={'subtotal','discount','total','provider_merchant_rule_basis','delivery_fee_customer','courier_collection','provider_operational_payment_verified'}
        r={k:v for k,v in r.items() if k not in omit}
        assert not (set(r)&omit) and r['items'][0]['name']=='Fixture'
        self.writes.append(('operational',r));return {'status':'admitted'}
normal=DB();assert process_direct_order(row,Reader(data),normal,process_new_order,enabled=True,now=lambda:now)['status']=='admitted'
assert normal.writes[0][0]=='normal' and normal.writes[0][1]['total']==28
uncertain=DB(True);assert process_direct_order(row,Reader(data),uncertain,process_new_order,enabled=True,now=lambda:now)['status']=='retry'
assert [x[0] for x in uncertain.writes]==['normal']
missing=copy.deepcopy(data);missing.pop('price');missing['status']=200
recovery=DB();review=dict(row,state='review')
assert recover_one(review,recovery,Reader(missing),process_new_order,project,request_id,exact_id,now)==('admitted',True)
assert recovery.writes[0][0]=='operational' and recovery.writes[0][1]['provider_status']==200
terminal=DB();missing['status']=600
assert recover_one(review,terminal,Reader(missing),process_new_order,project,request_id,exact_id,now)[1] is False
assert not terminal.writes
print(json.dumps({'request_id':request_id(oid),'checks':7}))
'''

def main():
    source=pathlib.Path(sys.argv[1] if len(sys.argv)>1 else '/opt/pitacco-99food-production/v4')
    files={}
    for name,digest in HASHES.items():
        raw=(source/name).read_bytes()
        if hashlib.sha256(raw).hexdigest()!=digest: raise RuntimeError('SOURCE_CHANGED:'+name)
        files[name]=raw.decode('utf-8')
    print('V4_BASELINE_16_MODULES_OK',flush=True)
    reqs=set()
    with tempfile.TemporaryDirectory(prefix='pitacco-3c-offline-') as tmp:
        for i in range(1,4):
            path=pathlib.Path(tmp)/str(i);path.mkdir(mode=0o700)
            app=str(9000000000000040000+i);shop=str(9000000000000050000+i);appshop='synthetic-shop-'+str(i)
            for name,s in files.items():
                if name in ('verify_event.py','inbox.py'):
                    for old,new in zip(OLD,(app,shop,appshop)):s=s.replace(old,new)
                if name=='verify_event.py':s+='\nPITACCO_STORE_ID='+repr(STORE)+'\n'
                if name=='project_order.py':
                    s=replace(s,'from verify_event import APP_ID,','from verify_event import PITACCO_STORE_ID, APP_ID,')
                    s=replace(s,'"production",APP_SHOP_ID,','"production",PITACCO_STORE_ID,')
                if name in ('admission_worker.py','direct_intake.py'):
                    s=replace(s,'from verify_event import ','from verify_event import PITACCO_STORE_ID, ')
                    s=replace(s,'admit(APP_SHOP_ID,' if name=='admission_worker.py' else 'admit_operational(APP_SHOP_ID,','admit(PITACCO_STORE_ID,' if name=='admission_worker.py' else 'admit_operational(PITACCO_STORE_ID,')
                if name=='review_recovery_host.py':s=replace(s,'    p=project(reader.detail(oid),oid)\n',RECOVERY+'    p=project(reader.detail(oid),oid)\n')
                (path/name).write_text(s,encoding='utf-8')
            result=subprocess.run([sys.executable,'-I','-B','-c',CHILD,str(path),STORE,'synthetic-shop-other','synthetic-key-other-only',str(i)],check=False,capture_output=True,text=True,timeout=30)
            if result.returncode: raise RuntimeError('CHILD_FAILED:'+result.stderr[-3000:])
            r=json.loads(result.stdout);reqs.add(r['request_id']);print('CONTA_'+str(i)+'_RECEPCAO_ADMISSAO_RECUPERACAO_OK',flush=True)
    assert len(reqs)==3
    print('IDENTIFICADORES_DISTINTOS_3_CONTAS_OK\nETAPA_3C_ENSAIO_HOST_INTAKE_OK\nPRODUCAO_PRESERVADA')
if __name__=='__main__':main()
