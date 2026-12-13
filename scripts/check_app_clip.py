import sys,plistlib,pathlib
app=pathlib.Path(sys.argv[1]); clips=list((app/'AppClips').glob('*.app'))
assert len(clips)==1, 'expected one embedded App Clip'
clip=clips[0]
def info(p):return plistlib.loads((p/'Info.plist').read_bytes())
c,h=info(clip),info(app)
assert 'NSAppClip' in c and c['CFBundleIdentifier'].startswith(h['CFBundleIdentifier']+'.')
assert all(c[k]==h[k] for k in ('CFBundleVersion','CFBundleShortVersionString'))
assert (clip/c['CFBundleExecutable']).is_file()
print(clip,c['CFBundleIdentifier'],sum(f.stat().st_size for f in clip.rglob('*') if f.is_file()))
