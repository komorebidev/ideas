# Gunicorn reads this file by itself when it starts in this folder.
# The start command (appCommandLine in bicep/flask.bicep) sets --bind and --timeout;
# everything else lives here, so changing it only needs an app deploy, not a Bicep deploy.

# One worker: each extra worker is a full copy of the app in memory (tight on the Free plan).
workers = 1

# Threads let that one worker answer several requests at once, so a slow
# Azure call (VM status, start/stop) doesn't hold up other page loads.
threads = 4
