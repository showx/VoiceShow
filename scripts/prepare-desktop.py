"""Bundle the installed model runtime and FFmpeg into the macOS app resources.

Model weights stay in the user's existing Hugging Face cache. No network download
is performed here. Rebuilds reuse a matching prepared Python runtime.
"""
import json
from pathlib import Path
import shutil
import subprocess

ROOT = Path(__file__).resolve().parent.parent
DEST = ROOT / 'src-tauri' / 'runtime'
DEST.mkdir(parents=True, exist_ok=True)

def call(args):
    return subprocess.check_output([str(a) for a in args], text=True).strip()

def copy_runtime(environment, target):
    executable = ROOT / environment / 'bin' / 'python'
    if not executable.exists():
        if environment == '.venv-mlx':
            raise SystemExit('请先运行 npm run model:setup 安装本机模型环境。')
        if target.exists():
            shutil.rmtree(target)
        return
    details = json.loads(call([executable, '-c', 'import sys,sysconfig,json; print(json.dumps([sys.base_prefix,sysconfig.get_path("purelib"),f"python{sys.version_info.major}.{sys.version_info.minor}"]))']))
    base, packages, version = details
    fingerprint = call([executable, '-c', "import importlib.metadata as m; print('\\n'.join(sorted(d.metadata['Name'] + '==' + d.version for d in m.distributions())))"])
    # Older MLX environments also installed a separate HTTP server. Keep the
    # source environment intact and leave its optional server packages out.
    ignore = ['__pycache__', '*.pyc']
    if environment == '.venv-mlx':
        ignore += ['fastapi', 'fastapi-*.dist-info', 'uvicorn', 'uvicorn-*.dist-info',
                   'starlette', 'starlette-*.dist-info', 'python_multipart', 'python_multipart-*.dist-info', 'multipart']
    fingerprint = json.dumps([base, version, ignore, fingerprint])
    marker = target / '.voiceshow-packages'
    if not marker.exists() or marker.read_text() != fingerprint:
        print(f'准备内置 Python 环境：{environment}', flush=True)
        if target.exists():
            shutil.rmtree(target)
        shutil.copytree(Path(base).resolve(), target, symlinks=True, ignore=shutil.ignore_patterns('__pycache__', '*.pyc', '*.a'))
        shutil.copytree(packages, target / 'lib' / version / 'site-packages', dirs_exist_ok=True, symlinks=True, ignore=shutil.ignore_patterns(*ignore))
        marker.write_text(fingerprint)
    else:
        print(f'复用内置 Python 环境：{environment}', flush=True)

copy_runtime('.venv-mlx', DEST / 'python-mlx')
copy_runtime('.venv-f5', DEST / 'python-f5')
bridge = DEST / 'model_bridge'
if bridge.exists():
    shutil.rmtree(bridge)
bridge.mkdir()
for name in ('__init__.py', 'worker.py', 'inference.py'):
    shutil.copy2(ROOT / 'model_bridge' / name, bridge / name)

# Homebrew FFmpeg links to other Homebrew libraries. Copy the transitive library
# closure and rewrite load paths, so the app does not require Homebrew at runtime.
bin_dir, lib_dir = DEST / 'bin', DEST / 'lib'
bin_dir.mkdir(exist_ok=True)
lib_dir.mkdir(exist_ok=True)
pending = []
for name in ['ffmpeg', 'ffprobe']:
    source = shutil.which(name)
    if not source:
        raise SystemExit('缺少 FFmpeg，请先安装 brew install ffmpeg。')
    pending.append((Path(source).resolve(), bin_dir / name))
seen = {}
def resolve_dependency(dependency, source):
    if dependency.startswith('@loader_path/'):
        return (source.parent / dependency.removeprefix('@loader_path/')).resolve()
    if dependency.startswith('@rpath/'):
        name = dependency.removeprefix('@rpath/')
        candidates = [source.parent / name]
        lines = call(['otool', '-l', source]).splitlines()
        for index, line in enumerate(lines):
            if line.strip() == 'cmd LC_RPATH':
                path_line = next((item.strip() for item in lines[index:index+5] if item.strip().startswith('path ')), '')
                rpath = path_line.removeprefix('path ').split(' (')[0]
                rpath = rpath.replace('@loader_path', str(source.parent))
                candidates.append(Path(rpath) / name)
        match = next((p.resolve() for p in candidates if p.exists()), None)
        if match is None:
            raise RuntimeError(f'无法打包动态库 {dependency}（来源 {source}）')
        return match
    return Path(dependency)

while pending:
    source, destination = pending.pop(0)
    if destination in seen:
        if seen[destination] != source:
            raise RuntimeError(f'动态库名称冲突：{destination.name}')
        continue
    seen[destination] = source
    shutil.copy2(source, destination)
    destination.chmod(destination.stat().st_mode | 0o200)
    dependencies = [line.strip().split(' (')[0] for line in call(['otool', '-L', source]).splitlines()[1:]]
    for dependency in dependencies:
        if dependency.startswith('/System/') or dependency.startswith('/usr/lib/'):
            continue
        dep = resolve_dependency(dependency, source).resolve()
        if str(dep).startswith('/System/') or str(dep).startswith('/usr/lib/'):
            continue
        local = lib_dir / dep.name
        pending.append((dep, local))
        relative = '@loader_path/' + ('../lib/' if destination.parent == bin_dir else '') + dep.name
        subprocess.run(['install_name_tool', '-change', dependency, relative, str(destination)], check=True, capture_output=True)
    if destination.suffix == '.dylib':
        subprocess.run(['install_name_tool', '-id', '@loader_path/' + destination.name, str(destination)], check=True, capture_output=True)
    subprocess.run(['codesign', '--force', '--sign', '-', str(destination)], check=True, capture_output=True)

print(f'运行时准备完成，打包了 {len(seen)} 个音频程序/动态库。', flush=True)
subprocess.run([str(bin_dir / 'ffmpeg'), '-version'], check=True, stdout=subprocess.DEVNULL)
subprocess.run([str(DEST / 'python-mlx/bin/python3'), '-B', '-c', 'import mlx.core, soundfile; from mlx_audio.tts.utils import load_model; print("内置 MLX / soundfile 检查通过")'], check=True)
