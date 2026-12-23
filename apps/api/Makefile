.PHONY: build-ApiFunction build-NoticeWorker
build-ApiFunction build-NoticeWorker:
	mkdir -p "$(ARTIFACTS_DIR)"
	cp aws_backend.py app.py gps_activity.py gps_checks.py motion_shadow.py ota.py notices.py "$(ARTIFACTS_DIR)/"
	python3 -m pip install --disable-pip-version-check -r requirements.txt --target "$(ARTIFACTS_DIR)"
