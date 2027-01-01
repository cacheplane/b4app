import ctypes, sys
lib = ctypes.CDLL(sys.argv[1])
P = ctypes.c_void_p; S = ctypes.c_char_p; I = ctypes.c_int
for name, res, args in [("PQconnectdb", P, [S]), ("PQstatus", I, [P]), ("PQexec", P, [P, S]), ("PQresultStatus", I, [P]),
    ("PQntuples", I, [P]), ("PQnfields", I, [P]), ("PQfname", S, [P, I]), ("PQgetvalue", S, [P, I, I]),
    ("PQerrorMessage", S, [P]), ("PQfinish", None, [P])]:
    f = getattr(lib, name); f.restype = res; f.argtypes = args
c = lib.PQconnectdb(sys.argv[2].encode())
if lib.PQstatus(c): sys.exit(lib.PQerrorMessage(c).decode())
def run(sql):
    r = lib.PQexec(c, sql.encode())
    if lib.PQresultStatus(r) not in (1, 2): sys.exit(lib.PQerrorMessage(c).decode())
    for row in range(lib.PQntuples(r)):
        print({lib.PQfname(r, f).decode(): lib.PQgetvalue(r, row, f).decode() for f in range(lib.PQnfields(r))})
run("BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY"); run("SET LOCAL statement_timeout='60s'")
if len(sys.argv) > 4: run(sys.argv[4])
for q in open(sys.argv[3]).read().split(";\n"):
    if q.strip(): run(q)
run("ROLLBACK"); lib.PQfinish(c)
