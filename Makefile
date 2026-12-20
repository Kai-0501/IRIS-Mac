.PHONY: test demo mac-test lab probe setup
test:
	python3 -m unittest discover -s tests -v
	@for f in tools/*.sh; do bash -n "$$f" || exit 1; done
demo:
	python3 -m iris "show Cards"
mac-test:
	swift test --package-path mac
	swift build --package-path mac
lab:
	IRIS_KEY_FILE="$(CURDIR)/.local/session.key" swift run --package-path mac IRIS
probe:
	swift run --package-path mac AXProbe
setup:
	bash tools/build.sh planner
	python3 tools/weights.py get q4
