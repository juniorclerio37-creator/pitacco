"""Minimal contact-only source patch. Never replace a live v4 with main."""
import ast

def patch_source(source):
    tree=ast.parse(source)
    functions={n.name:n for n in tree.body if isinstance(n,ast.FunctionDef)}
    edits=[]
    for name in ("prepare_receipt","prepare_verified_own"):
        node=functions.get(name)
        if node is None:raise ValueError("missing_"+name)
        final=node.body[-1]
        if not isinstance(final,ast.Return) or not isinstance(final.value,ast.Name) or final.value.id!="result":
            raise ValueError("unexpected_return_"+name)
        if not any(isinstance(n,ast.Name) and isinstance(n.ctx,ast.Store) and n.id=="address" for n in ast.walk(node)):
            raise ValueError("missing_address_"+name)
        if "attach_real_contact" in ast.get_source_segment(source,node):
            raise ValueError("already_patched_"+name)
        indent=" "*final.col_offset
        edits.append((final.lineno-1,indent+"from customer_contact import attach_real_contact\n"+indent+'attach_real_contact(result.get("receipt"),address)\n'))
    lines=source.splitlines(keepends=True)
    for index,addition in sorted(edits,reverse=True):
        lines[index:index]=[addition]
    patched="".join(lines)
    compile(patched,"pitacco_receipt.py","exec")
    return patched
