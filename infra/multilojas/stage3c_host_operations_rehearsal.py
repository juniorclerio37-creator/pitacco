#!/usr/bin/env python3
"""Offline-only extension of approved intake rehearsal; never deploys workers."""
import hashlib, pathlib, subprocess, sys, tempfile
import stage3c_host_intake_rehearsal as intake

EXTRA={
 'token_renewal.py':'1f34700a2aefcda27056aca66844e0965250e81033da2bc4e270e2fabf2476b1',
 'token_reader.py':'b7adb5f40b63aebd3dc6cc9215d79631dacae36933bef0606339ea240f1fd4d6',
 'provider_reader.py':'2e85f1fee2ac2406748dd69848930cca0d0d0523c77af0a84ada48c9eaa2a1f9',
 'provider_writer.py':'c0c1ede7220f28a9e2ab3b4505d73a3b8d4764337849831b6ae389154697c507',
 'order_actions.py':'49dca0d6b56ac010f14178ec18451d3a40f6076bb01b5d03eac4cffe3ff3ea86',
 'action_worker.py':'53a7fe090defc6983cbbbcadaf0a400f70a9b91899781cec4efddedecd1b23b9',
 'own_delivery_plan.py':'1a757f70c8d1fceb1e00e54deb00020214245e2ba893989d2ee1a1f153634eda',
 'own_delivery_executor.py':'0444137101f7ff570a2c78af55eee7ecd3280daffc715061633d77105d1f6314',
 'lifecycle_projection.py':'4836097d7d427f350ddd23e1b0642f84d788d68463a72c359d0af76dfb0adc5c',
 'database_adapter.py':'fd85af2275202facd610ac3db478a76cacd79a6c569ae283335825f248e71df3',
 'operational_database.py':'4d528ac9556e9bf1d8bdd37ed3d31996b49a1c6d61072ef7acea28298b6fe06f',
 'cache_current_token.py':'ce9be108dce8ec411679a5b979271f6d4b318da82f8f02072c0ee2779e496145',
 'courier_code_adapter.py':'132b14ebf5093166fbcebabec7d59d04d4c1ca67dd7632c94260da5d53084992',
 'logistics_worker.py':'016791471efbcdd8b62f1031ad7c6fa31316b477ad3c07a3a4cfac0094540cd8',
}
CHILD=r'''
import contextlib, uuid
from token_renewal import renew, SETTLE
from token_reader import read_token
from order_actions import execute
from own_delivery_executor import execute_own_delivery
from own_delivery_plan import TRACK,VERIFY,DISPATCH
from verify_event import PITACCO_STORE_ID

def newid(): return str(uuid.uuid4())
def official(status):
    x=copy.deepcopy(data);x['status']=status
    return {'errno':0,'data':x}
class Renewal:
    def __init__(self):self.exp=now+60;self.intent=None;self.refreshes=0;self.commits=0;self.t=now;self.next_exp=self.exp;self.shop=SHOP_ID
    @contextlib.contextmanager
    def lease(self):yield True
    def inspect(self):return {'expiry':self.exp}
    def pending(self):return self.intent
    def reserve_get(self,t,interval):return True
    def get(self):return {'errno':0,'data':{'app_id':APP_ID,'app_shop_id':APP_SHOP_ID,'auth_token':'synthetic-token-'+n,'token_expiration_time':self.next_exp}}
    def reserve_refresh(self,expiry,t):assert self.intent is None;self.intent={'expiry':expiry,'started':t};return True
    def refresh(self):assert self.intent is not None;self.refreshes+=1;raise RuntimeError('synthetic_timeout')
    def verify_shop(self,token):return self.shop
    def commit(self,token,exp,intent):assert intent==self.intent;self.exp=exp;self.intent=None;self.commits+=1;return True
r=Renewal();clock=lambda:r.t
assert renew(r,enabled=True,clock=clock)['status']=='review' and r.refreshes==1
assert renew(r,enabled=True,clock=clock)['status']=='settling' and r.refreshes==1
r.t+=SETTLE+1;r.next_exp=r.t+3600;r.shop='1'
assert renew(r,enabled=True,clock=clock)['status']=='review' and r.commits==0
r.shop=SHOP_ID
assert renew(r,enabled=True,clock=clock)['status']=='renewed' and r.refreshes==1 and r.commits==1
cache={'app_id':APP_ID,'shop_id':SHOP_ID,'app_shop_id':APP_SHOP_ID,'token':'synthetic-token-'+n,'expiry':r.exp}
assert read_token(now=clock,load=lambda:json.dumps(cache).encode())==cache['token']
try:read_token(now=clock,load=lambda:json.dumps(dict(cache,shop_id='1')).encode())
except ValueError:pass
else:raise AssertionError('wrong token scope')
print('RENEWAL_OK')
receipt={'external_order_id':oid,'environment':'production','provider_app_id':APP_ID,'provider_shop_id':SHOP_ID,'provider_app_shop_id':APP_SHOP_ID,'is_test':False,'test':False,'provider_sandbox':False,'logistics':'loja','provider_status':100}
local={'id':newid(),'store_id':PITACCO_STORE_ID,'source':'99food','request_id':request_id(oid),'status':'pending','preparation_status':'preparing','receipt':receipt}
class Actions:
    def __init__(self,before,after,fail=False):self.status=before;self.after=after;self.fail=fail;self.reserved=False;self.sent=0;self.states=[];self.commits=0
    def authorize(self,l,a,auto):return l['store_id']==PITACCO_STORE_ID
    def detail(self,x):assert x==oid;return official(self.status)
    def reserve(self,*args):assert not self.reserved;self.reserved=True;return newid()
    def send(self,path,params):
        assert self.reserved and self.sent==0 and params['order_id']==int(oid);self.sent+=1
        if self.fail:raise RuntimeError('synthetic_timeout')
        self.status=self.after;return {'errno':0,'data':True}
    def record(self,j,state,errno):self.states.append(state);return True
    def commit(self,*args):self.commits+=1;return True
for action,before,after in [('confirm',100,200),('ready',200,400),('cancel',400,921)]:
    l=copy.deepcopy(local);l['receipt']['provider_status']=before
    if before!=100:l['status']='accepted'
    ad=Actions(before,after);opts={'reason_id':1010} if action=='cancel' else {}
    assert execute(l,action,ad,enabled=True,automatic=action=='confirm',**opts)['status']=='confirmed'
    assert ad.sent==1 and ad.commits==1
    bad=Actions(before,after,True);assert execute(l,action,bad,enabled=True,**opts)['status']=='review'
    assert bad.sent==1 and bad.commits==0 and bad.states==['uncertain']
try:execute(dict(local,store_id=newid()),'confirm',Actions(100,200),enabled=True)
except ValueError:pass
else:raise AssertionError('cross store action')
print('ACTIONS_OK')
actor=newid();courier=newid();delivery=newid(); order=copy.deepcopy(local);order.update(status='accepted',preparation_status='ready');order['receipt']['provider_status']=400
state={'authorized':True,'admitted':True,'order':order,'delivery':{'id':delivery,'store_id':PITACCO_STORE_ID,'order_id':order['id'],'courier_id':courier,'source':'99food','logistics_provider':'loja','status':'retirada','collected_at':now-60,'arrived_at':now-10,'delivery_code_verified_at':None,'requires_delivery_code':True},'courier':{'id':courier,'store_id':PITACCO_STORE_ID,'active':True,'fleet_type':'propria','provider_info':{'courier_name':'Fixture Courier','courier_first_name':'Fixture','courier_last_name':'Courier','courier_phone_code':'+55','courier_phone':'21900000000'}},'custody_confirmed':True,'return_active':False,'departure_confirmed':True,'dispatch_confirmed':True,'ready_after_departure':True,'arrival_confirmed':True,'gps_courier_id':courier,'coordinate':{'latitude':-22.75,'longitude':-43.43,'timestamp':now},'limit_time':{'pickup_time':now-60,'delivery_time':now+2100}}
class Own:
    def __init__(self,action,fail=False):self.s=copy.deepcopy(state);self.sent=0;self.commits=0;self.records=[];self.action=action;self.fail=fail;self.status=200 if action=='dispatch' else 400;self.j=newid();self.reserved=False;self.s['order']['receipt']['provider_status']=self.status;self.s['dispatch_confirmed']=action!='dispatch'
    def load(self,d,a,action):return self.s if (d,a,action)==(delivery,actor,self.action) else None
    def detail(self,x):assert x==oid;return official(self.status)
    def reserve(self,*args):assert not self.reserved;self.reserved=True;return self.j
    def can_send(self,j,*args):return j==self.j and self.reserved and self.sent==0
    def send(self,j,path,params):
        assert j==self.j and self.reserved and self.sent==0;self.sent+=1
        assert path=={'track':TRACK,'dispatch':DISPATCH,'verify_code':VERIFY}[self.action]
        if self.fail:raise RuntimeError('synthetic_timeout')
        if self.action=='verify_code':self.status=600
        if self.action=='dispatch':self.status=400
        return {'errno':0,'data':True}
    def record(self,j,s,errno):assert j==self.j;self.records.append(s);return True
    def commit(self,*args):self.commits+=1;return True
    def commit_track(self,j):self.commits+=1;return True
for action in ['dispatch','track','verify_code']:
    ad=Own(action);opts={'code':'1234'} if action=='verify_code' else {}
    res=execute_own_delivery(delivery,actor,action,ad,enabled=True,clock=lambda:now,**opts)
    assert res['status']==('acknowledged' if action=='track' else 'confirmed'),res
    assert ad.sent==1 and ad.commits==1
    bad=Own(action,True);assert execute_own_delivery(delivery,actor,action,bad,enabled=True,clock=lambda:now,**opts)['status']=='review'
    assert bad.sent==1 and bad.commits==0 and bad.records==['uncertain']
old=Own('track');old.s['coordinate']['timestamp']=now-61
try:execute_own_delivery(delivery,actor,'track',old,enabled=True,clock=lambda:now)
except ValueError:pass
else:raise AssertionError('stale GPS sent')
assert old.sent==0 and not old.reserved
print('LOGISTICS_OK')
'''
def main():
    source=pathlib.Path(sys.argv[1] if len(sys.argv)>1 else '/opt/pitacco-99food-production/v4')
    files={}
    for name,digest in (intake.HASHES|EXTRA).items():
        raw=(source/name).read_bytes()
        if hashlib.sha256(raw).hexdigest()!=digest:raise RuntimeError('SOURCE_CHANGED:'+name)
        files[name]=raw.decode('utf-8')
    print('V4_BASELINE_30_MODULES_OK',flush=True)
    prefix=intake.CHILD.split('def event(d, appshop=APP_SHOP_ID):',1)[0]
    with tempfile.TemporaryDirectory(prefix='pitacco-3c-operations-') as tmp:
        for i in range(1,4):
            p=pathlib.Path(tmp)/str(i);p.mkdir(mode=0o700)
            app=str(9000000000000040000+i);shop=str(9000000000000050000+i);appshop='synthetic-shop-'+str(i)
            for name,s in files.items():
                if name in ('verify_event.py','inbox.py'):
                    for old,new in zip(intake.OLD,(app,shop,appshop)):s=s.replace(old,new)
                if name=='verify_event.py':s+='\nPITACCO_STORE_ID='+repr(intake.STORE)+'\n'
                if name=='project_order.py':
                    s=intake.replace(s,'from verify_event import APP_ID,','from verify_event import PITACCO_STORE_ID, APP_ID,')
                    s=intake.replace(s,'"production",APP_SHOP_ID,','"production",PITACCO_STORE_ID,')
                if name in ('order_actions.py','own_delivery_plan.py'):
                    s=intake.replace(s,'from verify_event import APP_ID,','from verify_event import PITACCO_STORE_ID, APP_ID,')
                    s=intake.replace(s,'local.get("store_id")!=APP_SHOP_ID' if name=='order_actions.py' else 'x.get("store_id") == APP_SHOP_ID','local.get("store_id")!=PITACCO_STORE_ID' if name=='order_actions.py' else 'x.get("store_id") == PITACCO_STORE_ID')
                (p/name).write_text(s,encoding='utf-8')
            result=subprocess.run([sys.executable,'-I','-B','-c',prefix+CHILD,str(p),intake.STORE,'synthetic-shop-other','synthetic-key-other-only',str(i)],capture_output=True,text=True,timeout=30)
            if result.returncode:raise RuntimeError('CHILD_FAILED:'+result.stderr[-3000:])
            assert result.stdout.splitlines()==['RENEWAL_OK','ACTIONS_OK','LOGISTICS_OK'],result.stdout
            print('CONTA_'+str(i)+'_RENOVACAO_ACOES_GPS_PIN_OK',flush=True)
    print('ETAPA_3C_ENSAIO_HOST_OPERATIONS_OK')
if __name__=='__main__':main()
