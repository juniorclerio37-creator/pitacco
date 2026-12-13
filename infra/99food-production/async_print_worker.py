"""Independent print fanout. Never sends a provider mutation or physical print."""
from database_adapter import Database
def cycle(db):
    return db.query("SELECT to_jsonb(pitacco_private.food99_async_print_tick())")
def main():
    db=Database()
    for _ in range(8):
        status=cycle(db)
        print("99FOOD_ASYNC_PRINT",status,flush=True)
        if status in ("idle","disabled","busy","retry"):break
if __name__=="__main__":
    try:main()
    except Exception:raise SystemExit("99FOOD_ASYNC_PRINT_RETRY") from None
