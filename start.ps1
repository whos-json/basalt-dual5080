# Starts the Basalt server. The CUDA 13 runtime DLLs come from the venv's nvidia-* wheels, not a system CUDA install.
$env:PATH = "$PSScriptRoot\.venv\Lib\site-packages\nvidia\cu13\bin\x86_64;$env:PATH"
& "$PSScriptRoot\bin\basalt.exe" serve --config "$PSScriptRoot\basalt_config.json" @args
