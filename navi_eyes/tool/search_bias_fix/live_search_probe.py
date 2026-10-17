"""Public test-point probe. Prints only status, result names/context/order."""
import json
from pathlib import Path
import urllib.request
import urllib.error

endpoint = 'https://navi-eyes-routes-proxy.navi-eyes.workers.dev/v1/places:search'
# Public synthetic test point near central Villavicencio, never device GPS.
public_point = {'latitude': 4.15, 'longitude': -73.63}
reports = []
for text, focus in [('centro comercial', False), ('centro comercial', True), ('centro comercial Bogotá', True)]:
    body = {'text': text}
    if focus:
        body['location'] = public_point
    request = urllib.request.Request(endpoint, data=json.dumps(body).encode(),
                                     headers={'Content-Type': 'application/json'}, method='POST')
    report = {'query': text, 'focus_requested': focus}
    try:
        with urllib.request.urlopen(request, timeout=20) as response:
            report['status'] = response.status
            payload = json.load(response)
            report['results'] = [{'order': i + 1, 'name': item.get('displayName'),
                                  'context': item.get('context')}
                                 for i, item in enumerate(payload.get('results', []))]
    except urllib.error.HTTPError as error:
        report['status'] = error.code
        report['error'] = 'Public Worker rejected the request; body deliberately omitted.'
    except Exception:
        report['status'] = None
        report['error'] = 'Network/unavailable/malformed response; raw details deliberately omitted.'
    reports.append(report)
print(json.dumps(reports, ensure_ascii=True, indent=2))
Path(__file__).with_name('live_probe_results.json').write_text(
    json.dumps(reports, ensure_ascii=False, indent=2), encoding='utf-8')
