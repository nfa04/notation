# Shows what a run of tool/no_reexports.dart changed, by comparing each file of a commit with its parent:
#   python3 tool/no_reexports_check.py <commit>
# The commit is the run of the script alone (before the patch of words, the layer list and the inventory).
import subprocess,re,sys,collections
def git(*a): return subprocess.run(['git',*a],capture_output=True,text=True,check=True).stdout
rev=sys.argv[1]
status=[l.split('\t') for l in git('diff','--no-renames','--name-status',rev+'~1',rev).splitlines()]
directive=re.compile(r'^\s*(import|export)\b')
def blank(line): return re.sub(r'''(['"])[^'"]+\.dart\1''','U',line)
def paths(text): return re.sub(r'(packages/notation_content/)?lib/[A-Za-z0-9_/]+\.dart','P',text)
kinds=collections.Counter(); bad=[]
for st,f in status:
    if st=='D':
        kinds['deleted']+=1
        body=[l for l in git('show',f'{rev}~1:{f}').splitlines() if l.strip() and not l.strip().startswith('//') and not l.startswith('library')]
        if not all(l.strip().startswith(('export','show')) for l in body): bad.append((f,'deleted file had code'))
        continue
    if st!='M': bad.append((f,st)); continue
    old=git('show',f'{rev}~1:{f}').splitlines(); new=git('show',f'{rev}:{f}').splitlines()
    if f=='test/pure_parts_test.dart':
        # only lines of its list of files go
        gone=collections.Counter(old)-collections.Counter(new)
        if collections.Counter(new)-collections.Counter(old) or not all(re.match(r"  'lib/[^']+',$",l) for l in gone): bad.append((f,'more than lines of the list'))
        else: kinds['lines of a list']+=1
        continue
    if f.startswith('docs/') or f=='test/core_imports_test.dart':
        # only paths differ
        if [paths(l) for l in old]!=[paths(l) for l in new]: bad.append((f,'more than paths'))
        else: kinds['paths only']+=1
        continue
    # everything that is not a directive is the same, line by line
    if [l for l in old if not directive.match(l)]!=[l for l in new if not directive.match(l)]: bad.append((f,'a line that is no directive')); continue
    o=collections.Counter(blank(l) for l in old if directive.match(l)); n=collections.Counter(blank(l) for l in new if directive.match(l))
    if o==n: kinds['quoted addresses only']+=1
    else: kinds['directive lines added or dropped']+=1; print('  ',f,'-',list((o-n).elements()),'+',list((n-o).elements()))
print(dict(kinds)); print('unexplained:',bad); sys.exit(1 if bad else 0)
