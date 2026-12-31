import Dispatch

import Nimble
import Quick
@testable import ReactiveSwift

private class Object {
	var value: Int = 0
}

class UnidirectionalBindingSpec: QuickSpec {
	override class func spec() {
		describe("BindingTarget") {
			var token: Lifetime.Token!
			var lifetime: Lifetime!

			beforeEach {
				token = Lifetime.Token()
				lifetime = Lifetime(token)
			}

			describe("closure binding target") {
				var target: BindingTarget<Int>?
				var optionalTarget: BindingTarget<Int?>?
				var value: Int?

				beforeEach {
					target = BindingTarget(lifetime: lifetime, action: { value = $0 })
					optionalTarget = BindingTarget(lifetime: lifetime, action: { value = $0 })
					value = nil
				}

				describe("non-optional target") {
					it("should pass through the lifetime") {
						expect(target!.lifetime).to(beIdenticalTo(lifetime))
					}

					it("should trigger the supplied setter") {
						expect(value).to(beNil())

						target!.action(1)
						expect(value) == 1
					}

					it("should accept bindings from properties") {
						expect(value).to(beNil())

						let property = MutableProperty(1)
						target! <~ property
						expect(value) == 1

						property.value = 2
						expect(value) == 2
					}
				}

				describe("target of optional value") {
					it("should pass through the lifetime") {
						expect(optionalTarget!.lifetime).to(beIdenticalTo(lifetime))
					}

					it("should trigger the supplied setter") {
						expect(value).to(beNil())

						optionalTarget!.action(1)
						expect(value) == 1
					}

					it("should accept bindings from properties") {
						expect(value).to(beNil())

						let property = MutableProperty(1)
						optionalTarget! <~ property
						expect(value) == 1

						property.value = 2
						expect(value) == 2
					}
				}

				describe("optional LHS binding with non-nil LHS at runtime") {
					it("should pass through the lifetime") {
						expect(target.bindingTarget.lifetime).to(beIdenticalTo(lifetime))
					}

					it("should accept bindings from properties") {
						expect(value).to(beNil())

						let property = MutableProperty(1)
						optionalTarget <~ property
						expect(value) == 1

						property.value = 2
						expect(value) == 2
					}
				}

				describe("optional LHS binding with nil LHS at runtime") {
					it("should pass through the empty lifetime") {
						let nilTarget: BindingTarget<Int>? = nil
						expect(nilTarget.bindingTarget.lifetime).to(beIdenticalTo(Lifetime.empty))
					}
				}
			}

			describe("key path binding target") {
				var target: BindingTarget<Int>!
				var object: Object!

				beforeEach {
					object = Object()
					target = BindingTarget(lifetime: lifetime, object: object, keyPath: \.value)
				}

				it("should pass through the lifetime") {
					expect(target.lifetime).to(beIdenticalTo(lifetime))
				}

				it("should trigger the supplied setter") {
					expect(object.value) == 0

					target.action(1)
					expect(object.value) == 1
				}

				it("should accept bindings from properties") {
					expect(object.value) == 0

					let property = MutableProperty(1)
					target <~ property
					expect(object.value) == 1

					property.value = 2
					expect(object.value) == 2
				}
			}

			it("should not deadlock on the same queue") {
				var value: Int?

				let target = BindingTarget(on: UIScheduler(),
				                           lifetime: lifetime,
				                           action: { value = $0 })

				let property = MutableProperty(1)
				target <~ property
				expect(value) == 1
			}

			it("should not deadlock on the main thread even if the context was switched to a different queue") {
				var value: Int?

				let queue = DispatchQueue(label: #file)

				let target = BindingTarget(on: UIScheduler(),
				                           lifetime: lifetime,
				                           action: { value = $0 })

				let property = MutableProperty(1)

				queue.sync {
					_ = target <~ property
				}

				expect(value).toEventually(equal(1))
			}

			it("should not deadlock even if the value is originated from the same queue indirectly") {
				var value: Int?

				let key = DispatchSpecificKey<Void>()
				DispatchQueue.main.setSpecific(key: key, value: ())

				let mainQueueCounter = Atomic(0)

				let setter: (Int) -> Void = {
					value = $0
					mainQueueCounter.modify { $0 += DispatchQueue.getSpecific(key: key) != nil ? 1 : 0 }
				}

				let target = BindingTarget(on: UIScheduler(),
				                           lifetime: lifetime,
				                           action: setter)

				let scheduler = QueueScheduler.makeForTesting()

				let property = MutableProperty(1)
				target <~ property.producer
					.start(on: scheduler)
					.observe(on: scheduler)

				expect(value).toEventually(equal(1))
				expect(mainQueueCounter.value).toEventually(equal(1))

				property.value = 2
				expect(value).toEventually(equal(2))
				expect(mainQueueCounter.value).toEventually(equal(2))
			}

			describe("observer binding operator") {
				it("should forward values to observer") {
					let targetPipe = Signal<Int?, Never>.pipe()
					let sourcePipe = Signal<Int?, Never>.pipe()
					let targetProperty = Property<Int?>(initial: nil, then: targetPipe.output)
					targetPipe.input <~ sourcePipe.output
					expect(targetProperty.value).to(beNil())
					sourcePipe.input.send(value: 1)
					expect(targetProperty.value).to(equal(1))
				}

				it("should terminate the binding immediately when the observer deinitializes while source is idle") {
					let sourcePipe = Signal<Int, Never>.pipe()
					var isDisposed = false
					var isInterrupted = false
					weak var weakCapturedObject: Object?

					var observer: Signal<Int, Never>.Observer? = Signal.Observer(value: { _ in })
					let disposable: Disposable = {
						let capturedObject = Object()
						weakCapturedObject = capturedObject
						return observer! <~ sourcePipe.output.producer
							.on(
								interrupted: { isInterrupted = true },
								disposed: { isDisposed = true },
								value: { _ in _ = capturedObject }
							)
					}()

					expect(disposable.isDisposed) == false
					expect(isDisposed) == false
					expect(isInterrupted) == false
					expect(weakCapturedObject).toNot(beNil())

					observer = nil

					expect(disposable.isDisposed) == true
					expect(isDisposed) == true
					expect(isInterrupted) == true
					expect(weakCapturedObject).to(beNil())
				}

				it("should terminate the binding when the observer deinitializes even after subsequent emissions") {
					let sourcePipe = Signal<Int, Never>.pipe()
					var receivedValues: [Int] = []
					var isDisposed = false

					var observer: Signal<Int, Never>.Observer? = Signal.Observer(value: { receivedValues.append($0) })
					let disposable = observer! <~ sourcePipe.output.producer.on(disposed: { isDisposed = true })

					sourcePipe.input.send(value: 1)
					expect(receivedValues) == [1]
					expect(disposable.isDisposed) == false
					expect(isDisposed) == false

					observer = nil

					expect(disposable.isDisposed) == true
					expect(isDisposed) == true

					sourcePipe.input.send(value: 2)
					expect(receivedValues) == [1]
					expect(disposable.isDisposed) == true
				}

				it("should terminate the binding when a pipe input observer deinitializes") {
					let sourcePipe = Signal<Int, Never>.pipe()
					let targetOutput: Signal<Int, Never>
					var targetInput: Signal<Int, Never>.Observer?
					(targetOutput, targetInput) = Signal<Int, Never>.pipe()

					var receivedValues: [Int] = []
					var isTargetInterrupted = false
					var isSourceDisposed = false

					targetOutput.observe { event in
						switch event {
						case let .value(value):
							receivedValues.append(value)
						case .interrupted:
							isTargetInterrupted = true
						case .completed, .failed:
							break
						}
					}

					let disposable = targetInput! <~ sourcePipe.output.producer.on(disposed: { isSourceDisposed = true })

					sourcePipe.input.send(value: 1)
					expect(receivedValues) == [1]
					expect(disposable.isDisposed) == false
					expect(isSourceDisposed) == false
					expect(isTargetInterrupted) == false

					targetInput = nil

					expect(disposable.isDisposed) == true
					expect(isSourceDisposed) == true
					expect(isTargetInterrupted) == true

					sourcePipe.input.send(value: 2)
					expect(receivedValues) == [1]
				}

				it("should stop forwarding values when manually disposed without terminating the observer") {
					let sourcePipe = Signal<Int, Never>.pipe()
					var receivedEvents: [Signal<Int, Never>.Event] = []
					var isSourceDisposed = false

					let observer = Signal<Int, Never>.Observer { receivedEvents.append($0) }
					let disposable = observer <~ sourcePipe.output.producer.on(disposed: { isSourceDisposed = true })

					sourcePipe.input.send(value: 1)
					expect(receivedEvents) == [.value(1)]

					disposable.dispose()
					expect(disposable.isDisposed) == true
					expect(isSourceDisposed) == true

					sourcePipe.input.send(value: 2)
					expect(receivedEvents) == [.value(1)]

					observer.send(value: 3)
					expect(receivedEvents) == [.value(1), .value(3)]
				}

				it("should terminate the binding when source completes without forwarding completed to the observer") {
					let sourcePipe = Signal<Int, Never>.pipe()
					var receivedEvents: [Signal<Int, Never>.Event] = []

					let observer = Signal<Int, Never>.Observer { receivedEvents.append($0) }
					let disposable = observer <~ sourcePipe.output

					sourcePipe.input.send(value: 1)
					sourcePipe.input.sendCompleted()

					expect(disposable.isDisposed) == true
					expect(receivedEvents) == [.value(1)]
				}

				it("should not deadlock when the observer deinitializes synchronously during value emission") {
					let sourcePipe = Signal<Int, Never>.pipe()
					var isDisposed = false
					var receivedValues: [Int] = []
					var observer: Signal<Int, Never>.Observer?

					observer = Signal.Observer(value: { value in
						receivedValues.append(value)
						if value == 1 {
							observer = nil
						}
					})

					let disposable = observer! <~ sourcePipe.output.producer.on(disposed: { isDisposed = true })

					sourcePipe.input.send(value: 1)
					expect(receivedValues) == [1]
					expect(disposable.isDisposed) == true
					expect(isDisposed) == true

					sourcePipe.input.send(value: 2)
					expect(receivedValues) == [1]
				}

				it("should handle concurrent bindings to the same observer safely") {
					let receivedCount = Atomic(0)
					var observer: Signal<Int, Never>.Observer? = Signal.Observer(value: { _ in
						receivedCount.modify { $0 += 1 }
					})

					let iterations = 64
					let pipes = (0..<iterations).map { _ in Signal<Int, Never>.pipe() }
					let disposables = Atomic<[Disposable]>([])

					DispatchQueue.concurrentPerform(iterations: iterations) { index in
						let pipe = pipes[index]
						let disposable = observer! <~ pipe.output
						disposables.modify { $0.append(disposable) }
						pipe.input.send(value: index)
						if index.isMultiple(of: 3) {
							pipe.input.sendCompleted()
						} else if index.isMultiple(of: 3) == false && index % 3 == 1 {
							disposable.dispose()
						}
					}

					expect(receivedCount.value) == iterations

					observer = nil

					for disposable in disposables.value {
						expect(disposable.isDisposed) == true
					}
				}

				it("should release resources for completed or disposed bindings before observer deinitializes") {
					let observer = Signal<Int, Never>.Observer(value: { _ in })
					var weakObjects: [() -> Object?] = []

					for index in 0..<200 {
						let pipe = Signal<Int, Never>.pipe()
						let object = Object()
						weakObjects.append { [weak object] in object }

						let disposable = observer <~ pipe.output.producer.on(value: { _ in _ = object })
						if index.isMultiple(of: 2) {
							pipe.input.sendCompleted()
						} else {
							disposable.dispose()
						}
						expect(disposable.isDisposed) == true
					}

					for getter in weakObjects {
						expect(getter()).to(beNil())
					}
				}
			}
		}
	}
}
