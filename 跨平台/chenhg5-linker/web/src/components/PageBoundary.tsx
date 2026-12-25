import { Component, type ReactNode } from "react";

interface Props {
  children: ReactNode;
  title: string;
  body: string;
  retry: string;
}

// Keep navigation usable if a page fails while rendering live data.
export class PageBoundary extends Component<Props, { failed: boolean }> {
  state = { failed: false };

  static getDerivedStateFromError() {
    return { failed: true };
  }

  render() {
    if (!this.state.failed) return this.props.children;
    return (
      <div role="alert" className="flex flex-1 items-center justify-center p-8">
        <div className="card max-w-sm p-6 text-center">
          <h1 className="text-[15px] font-semibold">{this.props.title}</h1>
          <p className="mt-2 text-muted">{this.props.body}</p>
          <button className="btn-primary mx-auto mt-4" onClick={() => this.setState({ failed: false })}>
            {this.props.retry}
          </button>
        </div>
      </div>
    );
  }
}
