#!/usr/bin/env python3
"""TestFlight management helpers via App Store Connect API."""
import sys, os, json
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from asc import request

APP_ID = "6770254474"  # Mangaki


def cmd_builds():
    """List all builds for this app."""
    code, data = request("GET", f"/v1/builds?filter[app]={APP_ID}&limit=10&sort=-uploadedDate")
    if code != 200:
        print(f"ERROR {code}"); print(json.dumps(data, indent=2)); return
    for b in data.get("data", []):
        a = b["attributes"]
        print(f"  id={b['id']} | v{a.get('version','?')} build={a.get('version','?')} | uploaded={a.get('uploadedDate','')[:19]} | state={a.get('processingState','?')}")


def cmd_groups():
    """List beta groups for this app."""
    code, data = request("GET", f"/v1/apps/{APP_ID}/betaGroups?limit=20")
    if code != 200:
        print(f"ERROR {code}"); print(json.dumps(data, indent=2)); return
    for g in data.get("data", []):
        a = g["attributes"]
        print(f"  id={g['id']} | name='{a.get('name','?')}' | internal={a.get('isInternalGroup',False)} | created={a.get('createdDate','')[:10]}")


def cmd_create_internal_group(name: str):
    body = {
        "data": {
            "type": "betaGroups",
            "attributes": {
                "name": name,
                "isInternalGroup": True,
            },
            "relationships": {
                "app": {"data": {"type": "apps", "id": APP_ID}}
            }
        }
    }
    code, data = request("POST", "/v1/betaGroups", body)
    if code in (200, 201):
        print(f"✓ Created internal group: {data['data']['id']} ({name})")
        return data["data"]["id"]
    print(f"ERROR {code}:")
    print(json.dumps(data, indent=2))
    return None


def cmd_add_build_to_group(group_id: str, build_id: str):
    body = {"data": [{"type": "builds", "id": build_id}]}
    code, data = request("POST", f"/v1/betaGroups/{group_id}/relationships/builds", body)
    if code in (200, 201, 204):
        print(f"✓ Added build {build_id} to group {group_id}")
        return True
    print(f"ERROR {code}:")
    print(json.dumps(data, indent=2))
    return False


def cmd_users_list():
    code, data = request("GET", "/v1/users?limit=50")
    if code != 200:
        print(f"ERROR {code}"); print(json.dumps(data, indent=2)); return
    for u in data.get("data", []):
        a = u["attributes"]
        print(f"  id={u['id']} | {a.get('firstName','')} {a.get('lastName','')} <{a.get('username','')}> | roles={a.get('roles',[])}")


def cmd_add_user_to_group(group_id: str, user_id: str):
    """Add internal ASC user to beta group as internal tester."""
    body = {"data": [{"type": "betaTesters", "id": user_id}]}
    code, data = request("POST", f"/v1/betaGroups/{group_id}/relationships/betaTesters", body)
    if code in (200, 201, 204):
        print(f"✓ Added user {user_id} to group {group_id}")
        return True
    print(f"ERROR {code}:")
    print(json.dumps(data, indent=2))
    return False


def cmd_invite_external(email: str, first: str, last: str, group_id: str):
    """Create external beta tester invited to group."""
    body = {
        "data": {
            "type": "betaTesters",
            "attributes": {
                "email": email,
                "firstName": first,
                "lastName": last,
            },
            "relationships": {
                "betaGroups": {"data": [{"type": "betaGroups", "id": group_id}]}
            }
        }
    }
    code, data = request("POST", "/v1/betaTesters", body)
    if code in (200, 201):
        print(f"✓ Invited {email}")
        return data["data"]["id"]
    print(f"ERROR {code}:")
    print(json.dumps(data, indent=2))


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        print("Commands: builds | groups | create-internal <name> | add-build <group> <build>")
        print("          users | add-user <group> <user_id> | invite <email> <first> <last> <group>")
        sys.exit(1)
    cmd = sys.argv[1]
    args = sys.argv[2:]
    if cmd == "builds": cmd_builds()
    elif cmd == "groups": cmd_groups()
    elif cmd == "create-internal": cmd_create_internal_group(args[0])
    elif cmd == "add-build": cmd_add_build_to_group(args[0], args[1])
    elif cmd == "users": cmd_users_list()
    elif cmd == "add-user": cmd_add_user_to_group(args[0], args[1])
    elif cmd == "invite": cmd_invite_external(args[0], args[1], args[2], args[3])
    else:
        print(f"Unknown: {cmd}"); sys.exit(1)


if __name__ == "__main__":
    main()
