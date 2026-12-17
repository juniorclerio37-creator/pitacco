"""Optional explicit Brazilian own-delivery phone, matching the v4 normalization.
Never infer a customer's real phone from a locator or virtual phone.
"""
import re

def brazil_phone(value, calling_code=None):
    if not isinstance(value,str) or not value.strip() or len(value)>40:return None
    value=value.strip()
    if not re.fullmatch(r"\+?[0-9(). \-]+",value):return None
    digits=re.sub(r"[^0-9]","",value)
    if calling_code not in (None,"","55","+55",55):return None
    if len(digits) in (12,13) and digits.startswith("55"):digits=digits[2:]
    elif value.startswith("+"):return None
    if not re.fullmatch(r"[1-9][0-9](?:9[0-9]{8}|[2-9][0-9]{7})",digits):return None
    return "+55"+digits

def real_customer_phone(address):
    if not isinstance(address,dict) or address.get("country_code") not in (None,"","BR","br"):return None
    phone=brazil_phone(address.get("phone"),address.get("calling_code"))
    virtual=brazil_phone(address.get("virtual_phone_number"),"55")
    return phone if phone and phone!=virtual else None

def contact_from_detail(response):
    if not isinstance(response,dict) or response.get("errno")!=0:return None
    d=response.get("data")
    if not isinstance(d,dict):return None
    i=d.get("order_info");i=i if isinstance(i,dict) else {}
    a,b=d.get("receive_address"),i.get("receive_address")
    if a is not None and b is not None and a!=b:return None
    return real_customer_phone(a if a is not None else b)
