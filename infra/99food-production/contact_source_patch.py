"""Minimal live v4 admission patch; optional contact never gates intake."""
import ast

def patch_source(source):
    tree=ast.parse(source)
    nodes=[n for n in tree.body if isinstance(n,ast.FunctionDef) and n.name=="process_new_order"]
    if len(nodes)!=1:raise ValueError("missing_process_new_order")
    node=nodes[0]
    def is_detail(n):
        return (isinstance(n,ast.Assign) and len(n.targets)==1
            and isinstance(n.targets[0],ast.Name) and n.targets[0].id=="detail"
            and isinstance(n.value,ast.Call) and isinstance(n.value.func,ast.Attribute)
            and isinstance(n.value.func.value,ast.Name) and n.value.func.value.id=="reader"
            and n.value.func.attr=="detail")
    reads=[n for n in node.body if is_detail(n)]
    writes=[n for n in node.body if isinstance(n,ast.Assign) and isinstance(n.value,ast.Call)
            and isinstance(n.value.func,ast.Name) and n.value.func.id=="admit"]
    if len(reads)!=2 or len(writes)!=1 or not reads[0].lineno<reads[1].lineno<writes[0].lineno:
        raise ValueError("unexpected_intake_shape")
    write=writes[0]
    if len(write.value.args)!=5 or ast.unparse(write.value.args[4])!="candidate['receipt']":
        raise ValueError("unexpected_admission_args")
    if "attach_agreed_contact" in ast.get_source_segment(source,node):
        raise ValueError("already_patched")
    lines=source.splitlines(keepends=True)
    indent=" "*write.col_offset
    lines[write.lineno-1:write.lineno-1]=[indent+'attach_agreed_contact(candidate["receipt"],first_contact_phone,detail)\n']
    indent=" "*reads[0].col_offset
    lines[reads[0].end_lineno:reads[0].end_lineno]=[
        indent+"from customer_contact import contact_from_detail,attach_agreed_contact\n",
        indent+"first_contact_phone=contact_from_detail(detail)\n"]
    patched="".join(lines)
    compile(patched,"admission_worker.py","exec")
    return patched
