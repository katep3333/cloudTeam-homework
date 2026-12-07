"""Make the tests runnable without Azure SDKs installed (CI agents, quick local runs).
If the real SDKs are installed they are used; otherwise minimal stubs are injected."""
import sys
import types
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

try:
    import azure.servicebus  # noqa: F401
    import azure.storage.blob  # noqa: F401
    from azure.core.exceptions import ResourceExistsError  # noqa: F401
except ImportError:
    class ResourceExistsError(Exception):
        pass

    def _mod(name, **attrs):
        m = types.ModuleType(name)
        m.__dict__.update(attrs)
        sys.modules[name] = m
        return m

    _mod("azure")
    _mod("azure.core")
    _mod("azure.core.exceptions", ResourceExistsError=ResourceExistsError)
    _mod("azure.servicebus", ServiceBusClient=object)
    _mod("azure.storage")
    _mod("azure.storage.blob", BlobServiceClient=object)
    _mod("azure.identity", DefaultAzureCredential=object)
