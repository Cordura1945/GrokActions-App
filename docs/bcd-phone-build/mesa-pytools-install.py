# Check and unpack the downloaded Python tools for the Mesa build (no code from them is run here).
import sys,os,hashlib,zipfile,tarfile,shutil
D,SITE=sys.argv[1:3]
os.makedirs(SITE,exist_ok=True)
for line in open(D+"/picks.txt"):
    p,v,f,u,s,z=line.split()
    got=hashlib.sha256(open(D+"/"+f,"rb").read()).hexdigest()
    if got!=s: sys.exit("BAD HASH "+f)
    if f.endswith(".whl"):
        with zipfile.ZipFile(D+"/"+f) as zf:
            for n in zf.namelist():
                if n.startswith("/") or ".." in n.split("/"): sys.exit("bad name "+n)
            zf.extractall(SITE)
    else:
        x=D+"/x-"+p
        shutil.rmtree(x,ignore_errors=True)
        with tarfile.open(D+"/"+f) as tf: tf.extractall(x,filter="data")
        top=os.path.join(x,os.listdir(x)[0])
        src={"pyyaml":"lib/yaml","markupsafe":"src/markupsafe"}[p]
        dst=os.path.join(SITE,os.path.basename(src))
        shutil.rmtree(dst,ignore_errors=True)
        shutil.copytree(os.path.join(top,src),dst)
    print("ok",p,v)
print(sorted(os.listdir(SITE)))
