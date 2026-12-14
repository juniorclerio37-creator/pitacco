"""Brazilian customer contact from the documented 99Food receive_address.

Do not infer a real number from the virtual number or locator. Only use a
valid explicitly provided phone on the merchant's own delivery; no logging.
"""
import re

def brazil_phone(value, calling_code=None):
    if not isinstance(value,str) or not value.strip() or len(value)>40:
        return None
    value=value.strip()
    if not re.fullmatch(r"\+?[0-9(). \-]+",value):
        return None
    digits=re.sub(r"[^0-9]","",value)
    if calling_code not in (None,"","55","+55",55):
        return None
    if len(digits) in (12,13) and digits.startswith("55"):
        digits=digits[2:]
    elif value.startswith("+"):
        return None
    if not re.fullmatch(r"[1-9][0-9](?:9[0-9]{8}|[2-9][0-9]{7})",digits):
        return None
    return "+55"+digits

def real_customer_phone(address):
    if not isinstance(address,dict):
        return None
    if address.get("country_code") not in (None,"","BR","br"):
        return None
    number=brazil_phone(address.get("phone"),address.get("calling_code"))
    virtual=brazil_phone(address.get("virtual_phone_number"),"55")
    if not number or number==virtual:
        return None
    return number

def attach_real_contact(receipt,address):
    if not isinstance(receipt,dict) or receipt.get("source")!="99food" or receipt.get("environment")!="production" or receipt.get("logistics")!="loja":
        return receipt
    number=real_customer_phone(address)
    if number is not None:
        receipt["customer_phone"]=number
    return receipt

def contact_from_detail(response):
    """Optional contact must never cause an otherwise valid order to fail."""
    if not isinstance(response,dict) or response.get("errno")!=0:
        return None
    d=response.get("data")
    if not isinstance(d,dict):return None
    i=d.get("order_info")
    i=i if isinstance(i,dict) else {}
    a,b=d.get("receive_address"),i.get("receive_address")
    if a is not None and b is not None and a!=b:return None
    return real_customer_phone(a if a is not None else b)

def attach_agreed_contact(receipt,first_phone,second_detail):
    if (isinstance(receipt,dict) and receipt.get("source")=="99food"
        and receipt.get("environment")=="production" and receipt.get("logistics")=="loja"
        and first_phone is not None and first_phone==contact_from_detail(second_detail)):
        receipt["customer_phone"]=first_phone
    return receipt
