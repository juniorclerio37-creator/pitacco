"""Explicit, immutable 99Food production account identity.

The store ID is a Pitacco UUID; app_shop_id belongs to the provider.
They are equal in the legacy pilot but need not be equal in a new binding.
Construct only from a trusted, authorized backend registry, never an event.
"""
from dataclasses import dataclass
import uuid
from verify_event import APP_ID, APP_SHOP_ID, SHOP_ID, exact_id

def uuid_text(value):
    if not isinstance(value,str) or str(uuid.UUID(value))!=value:
        raise ValueError("invalid_store_identity")
    return value

@dataclass(frozen=True)
class ShopScope:
    store_id: str
    app_id: str
    app_shop_id: str
    shop_id: str
    connection_id: str = None

    def __post_init__(self):
        uuid_text(self.store_id)
        if self.connection_id is not None: uuid_text(self.connection_id)
        if exact_id(self.app_id)!=self.app_id or exact_id(self.shop_id)!=self.shop_id:
            raise ValueError("invalid_provider_identity")
        if not isinstance(self.app_shop_id,str) or not 0<len(self.app_shop_id)<=200 or self.app_shop_id.strip()!=self.app_shop_id:
            raise ValueError("invalid_app_shop")

    @property
    def provider_identity(self):
        return self.app_id,self.app_shop_id,self.shop_id

LEGACY_SCOPE=ShopScope(APP_SHOP_ID,APP_ID,APP_SHOP_ID,SHOP_ID)
