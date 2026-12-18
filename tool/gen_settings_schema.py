"""Export the official Config / ModuleConfig field list for the settings schema test.

python3 tool/gen_settings_schema.py > test/fixtures/settings_schema.json
(needs `pip install meshtastic`; the fixture was made with meshtastic 2.7.11)
"""
import json

from google.protobuf.descriptor import FieldDescriptor as F
from meshtastic.protobuf import config_pb2, module_config_pb2

KINDS = {
    F.TYPE_BOOL: 'bool', F.TYPE_UINT32: 'uint', F.TYPE_UINT64: 'uint', F.TYPE_INT32: 'int',
    F.TYPE_SINT32: 'int', F.TYPE_INT64: 'int', F.TYPE_FLOAT: 'float', F.TYPE_STRING: 'string',
    F.TYPE_ENUM: 'enum',
}

out = {}
for prefix, message in (('config', config_pb2.Config), ('module', module_config_pb2.ModuleConfig)):
    for section in message.DESCRIPTOR.fields:
        if section.message_type is None:
            continue
        fields = {}
        for f in section.message_type.fields:
            kind = 'other' if f.is_repeated else KINDS.get(f.type, 'other')
            fields[str(f.number)] = {
                'name': f.name,
                'kind': kind,
                'values': [v.number for v in f.enum_type.values] if kind == 'enum' else [],
                'deprecated': f.GetOptions().deprecated,
            }
        out[f'{prefix}-{section.number}'] = {'name': section.name, 'fields': fields}
print(json.dumps(out, indent=1, sort_keys=True))
